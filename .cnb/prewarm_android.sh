#!/usr/bin/env bash
# Run only in the disposable build stage of dependencies.Dockerfile.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
: "${TRAFARCH_PUB_SEED:?}" "${TRAFARCH_GRADLE_SEED:?}" "${ANDROID_HOME:?}" "${FLUTTER_ROOT:?}"
export FLUTTER_SUPPRESS_ANALYTICS=true PUB_CACHE="$TRAFARCH_PUB_SEED/pub-cache"
export GRADLE_USER_HOME="$PWD/.seed-gradle"
workers=${PREWARM_WORKERS:-32}
case "$workers" in 16|32|48) ;; *) echo "Unsupported prewarm worker count" >&2; exit 2 ;; esac
mkdir -p "$PUB_CACHE" "$GRADLE_USER_HOME"/{caches,init.d} .extra-gradle
cp pubspec.lock "$TRAFARCH_PUB_SEED/"
flutter --no-version-check pub get --enforce-lockfile --no-precompile
cmp pubspec.lock "$TRAFARCH_PUB_SEED/pubspec.lock"

# Use a writable copy for resolution. The final Docker stage overlays only
# changed files onto the untouched parent image, including updated indexes.
cmp android/gradle/wrapper/gradle-wrapper.properties "$TRAFARCH_GRADLE_SEED/gradle-wrapper.properties"
cp -a "$TRAFARCH_GRADLE_SEED/wrapper" "$GRADLE_USER_HOME/"
cp -a "$TRAFARCH_GRADLE_SEED/caches/modules-2" "$GRADLE_USER_HOME/caches/"
python3 .cnb/gradle_seed.py restore "$TRAFARCH_GRADLE_SEED" "$GRADLE_USER_HOME"
cp .cnb/gradle-repositories.init.gradle "$GRADLE_USER_HOME/init.d/trafarch-repositories.init.gradle"
cp .cnb/gradle-prewarm.init.gradle "$GRADLE_USER_HOME/init.d/trafarch-prewarm.init.gradle"
(
  cd android
  printf 'flutter.sdk=%s\nsdk.dir=%s\n' "$FLUTTER_ROOT" "$ANDROID_HOME" > local.properties
  wrapper=gradle/wrapper/gradle-wrapper.properties
  # Pin the mirror download against the upstream Gradle 9.7.1 binary digest.
  grep -q '^distributionUrl=.*/gradle-9\.7\.1-bin\.zip[[:space:]]*$' "$wrapper"
  printf '\ndistributionSha256Sum=acd53f1edaf02f1a8ff99879f8a34b302661a057d9b063ae9e35b552f804d20a\n' >> "$wrapper"
  echo "[cnb-perf] Public plugin prewarm workers=$workers"
  bash gradlew --no-daemon --parallel --max-workers="$workers" --build-cache --console=plain --info \
    -PunsignedApk=true -Pkotlin.incremental=true -Pkotlin.compiler.execution.strategy=daemon \
    -Ptarget-platform=android-arm,android-arm64,android-x64 -Psplit-per-abi=true \
    :app:trafArchWarmPublicDependencies > ../plugins.log
)
# Detailed Gradle diagnostics stay in the disposable image builder.
grep -E '^\[cnb-perf\] Maven prewarm external=[0-9]+ unresolved=[0-9]+$' plugins.log || true
python3 .cnb/gradle_seed.py collect "$GRADLE_USER_HOME" .extra-gradle plugins.log "$TRAFARCH_GRADLE_SEED"
