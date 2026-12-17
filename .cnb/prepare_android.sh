#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."

workers=${TRAFARCH_GRADLE_WORKERS:-32}
heap=${TRAFARCH_GRADLE_HEAP_GB:-12}
r8=${TRAFARCH_R8_THREADS:-auto}
kotlin=${TRAFARCH_KOTLIN_STRATEGY:-in-process}
case "${1:-}" in split|universal|all) ;; *) echo 'Invalid APK mode' >&2; exit 2 ;; esac
case "$workers" in 16|32|48|64) ;; *) echo 'Invalid Gradle worker limit' >&2; exit 2 ;; esac
case "$heap" in 8|12|16) ;; *) echo 'Invalid Gradle heap size' >&2; exit 2 ;; esac
case "$r8" in auto|24|32|40|48) ;; *) echo 'Invalid R8 thread count' >&2; exit 2 ;; esac
case "$kotlin" in daemon|in-process) ;; *) echo 'Invalid Kotlin compiler strategy' >&2; exit 2 ;; esac
: "${GRADLE_USER_HOME:?}" "${PUB_CACHE:?}" "${TRAFARCH_PUB_SEED:?}" "${TRAFARCH_GRADLE_SEED:?}" "${TRAFARCH_NODE_CACHE:?}"

# Only the CNB container gets these overrides. The home properties and init
# scripts are outside the persisted directories, as are signing and app outputs.
install -Dm644 .cnb/gradle-repositories.init.gradle "$GRADLE_USER_HOME/init.d/trafarch-repositories.init.gradle"
install -Dm644 .cnb/gradle-build.init.gradle "$GRADLE_USER_HOME/init.d/trafarch-build.init.gradle"
cat > "$GRADLE_USER_HOME/gradle.properties" <<EOF
org.gradle.caching=true
org.gradle.parallel=true
org.gradle.workers.max=$workers
org.gradle.jvmargs=-Xmx${heap}G -XX:MaxMetaspaceSize=4G -XX:ReservedCodeCacheSize=512m -XX:+UseParallelGC -XX:+HeapDumpOnOutOfMemoryError --enable-native-access=ALL-UNNAMED -Dfile.encoding=UTF-8
kotlin.incremental=true
kotlin.compiler.execution.strategy=$kotlin
EOF
if [[ "$r8" != auto ]]; then
  printf 'android.r8.threadPoolSize=%s\n' "$r8" >> "$GRADLE_USER_HOME/gradle.properties"
fi

echo "[cnb-perf] mode=$1 workers=$workers heap=${heap}GiB r8=$r8 kotlin=$kotlin"
# Only these directories are persisted. The links, properties, init scripts
# and daemon state live on the temporary volume shared by this run's jobs.
wrapper=android/gradle/wrapper/gradle-wrapper.properties
version=$(sed -nE 's/^distributionUrl=.*\/gradle-([0-9.]+)-bin\.zip[[:space:]]*$/\1/p' "$wrapper")
[[ "$version" =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "Unsupported Gradle distribution" >&2; exit 2; }
for cache in wrapper/dists caches/modules-2 caches/build-cache-1 caches/"$version"/{generated-gradle-jars,kotlin-dsl,groovy-dsl,transforms}; do
  dir="$TRAFARCH_NODE_CACHE/gradle/$cache"
  if [[ "$cache" == wrapper/dists && -d "$TRAFARCH_GRADLE_SEED/$cache" ]] &&
      cmp -s "$wrapper" "$TRAFARCH_GRADLE_SEED/gradle-wrapper.properties"; then
    dir="$TRAFARCH_GRADLE_SEED/$cache"
    echo "[cnb-perf] Gradle wrapper=image"
  fi
  mkdir -p "$dir" "$GRADLE_USER_HOME/${cache%/*}"
  ln -sT "$dir" "$GRADLE_USER_HOME/$cache"
  if [[ -n "$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
    echo "[cnb-perf] populated=$cache"
  fi
done
if [[ -d "${GRADLE_RO_DEP_CACHE:-}/modules-2" ]]; then
  echo "[cnb-perf] Maven cache=image+node"
fi

# Seed only the two content-based indexes from the matching public toolchain.
# Gradle can update or regenerate the copies, which expire with this run.
indexes=0
for index in kotlinDslCompileAvoidanceClasspathHashCache.bin resourceHashesCache.bin; do
  source_index="$TRAFARCH_GRADLE_SEED/classpath/$version/$index"
  if [[ -s "$source_index" ]]; then
    install -Dm644 "$source_index" "$GRADLE_USER_HOME/caches/$version/fileHashes/$index"
    indexes=$((indexes + 1))
  fi
done
echo "[cnb-perf] Gradle classpath indexes=$indexes"

node_pub="$TRAFARCH_NODE_CACHE/pub"
# The same immutable seed exists at the same path in both Android jobs.
# Do not copy thousands of files into the node volume on a cold start.
use_node_pub() {
  mkdir -p "$node_pub"
  ln -sfnT "$node_pub" "$PUB_CACHE"
  echo "[cnb-perf] Pub cache=node"
}
if [[ -d "$TRAFARCH_PUB_SEED/pub-cache" ]] && cmp -s pubspec.lock "$TRAFARCH_PUB_SEED/pubspec.lock" &&
    ! cmp -s pubspec.lock "$node_pub/.trafarch.lock"; then
  ln -sT "$TRAFARCH_PUB_SEED/pub-cache" "$PUB_CACHE"
  echo "[cnb-perf] Pub cache=image"
else
  use_node_pub
fi
export FLUTTER_SUPPRESS_ANALYTICS=true
flutter --no-version-check --version
"$ANDROID_HOME/build-tools/37.0.0/aapt" version
pub_start=$(date +%s%3N)
pub=(flutter --no-version-check pub get --enforce-lockfile --no-precompile)
if "${pub[@]}" --offline; then
  echo "[cnb-perf] Pub offline hit"
else
  echo "[cnb-perf] Pub offline miss, retrying with network"
  if [[ ! "$PUB_CACHE" -ef "$node_pub" ]]; then use_node_pub; fi
  "${pub[@]}"
fi
if [[ "$PUB_CACHE" -ef "$node_pub" ]]; then cp pubspec.lock "$node_pub/.trafarch.lock"; fi
echo "[cnb-perf] Pub elapsed=$(( $(date +%s%3N) - pub_start ))ms"
