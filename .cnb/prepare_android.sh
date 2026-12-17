#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."

workers=${TRAFARCH_GRADLE_WORKERS:-32}
heap=${TRAFARCH_GRADLE_HEAP_GB:-12}
case "${1:-}" in split|universal|all) ;; *) echo 'Invalid APK mode' >&2; exit 2 ;; esac
case "$workers" in 16|32|48|64) ;; *) echo 'Invalid Gradle worker limit' >&2; exit 2 ;; esac
case "$heap" in 8|12|16) ;; *) echo 'Invalid Gradle heap size' >&2; exit 2 ;; esac
: "${GRADLE_USER_HOME:?}" "${PUB_CACHE:?}" "${TRAFARCH_PUB_SEED:?}"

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
EOF

echo "[cnb-perf] mode=$1 workers=$workers heap=${heap}GiB"
for cache in wrapper/dists caches/modules-2 caches/build-cache-1 caches/9.7.1/{generated-gradle-jars,kotlin-dsl,groovy-dsl,transforms}; do
  dir="$GRADLE_USER_HOME/$cache"
  if [[ -d "$dir" && -n "$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
    echo "[cnb-perf] populated=$cache"
  fi
done
export FLUTTER_SUPPRESS_ANALYTICS=true
flutter --no-version-check --version
"$ANDROID_HOME/build-tools/37.0.0/aapt" version

pub_start=$(date +%s%3N)
mkdir -p "$PUB_CACHE"
if ! cmp -s pubspec.lock "$PUB_CACHE/.trafarch.lock" && cmp -s pubspec.lock "$TRAFARCH_PUB_SEED/pubspec.lock"; then
  cp -a "$TRAFARCH_PUB_SEED/pub-cache/." "$PUB_CACHE/"
  echo "[cnb-perf] Pub cache seeded from image"
fi
pub=(flutter --no-version-check pub get --enforce-lockfile --no-precompile)
if "${pub[@]}" --offline; then
  echo "[cnb-perf] Pub offline hit"
else
  echo "[cnb-perf] Pub offline miss, retrying with network"
  "${pub[@]}"
fi
cp pubspec.lock "$PUB_CACHE/.trafarch.lock"
echo "[cnb-perf] Pub elapsed=$(( $(date +%s%3N) - pub_start ))ms"
