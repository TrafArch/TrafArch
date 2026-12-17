#!/usr/bin/env bash
# Run only in the disposable build stage of dependencies.Dockerfile.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
: "${TRAFARCH_PUB_SEED:?}" "${TRAFARCH_GRADLE_SEED:?}" "${ANDROID_HOME:?}" "${FLUTTER_ROOT:?}"
export FLUTTER_SUPPRESS_ANALYTICS=true PUB_CACHE="$TRAFARCH_PUB_SEED/pub-cache"
export GRADLE_USER_HOME="$PWD/.seed-gradle"
mkdir -p "$PUB_CACHE" "$GRADLE_USER_HOME/init.d" "$TRAFARCH_GRADLE_SEED/caches"
cp pubspec.lock "$TRAFARCH_PUB_SEED/"
flutter --no-version-check pub get --enforce-lockfile --no-precompile
cmp pubspec.lock "$TRAFARCH_PUB_SEED/pubspec.lock"

cp .cnb/gradle-repositories.init.gradle "$GRADLE_USER_HOME/init.d/trafarch-repositories.init.gradle"
cp .cnb/gradle-prewarm.init.gradle "$GRADLE_USER_HOME/init.d/trafarch-prewarm.init.gradle"
(
  cd android
  printf 'flutter.sdk=%s\nsdk.dir=%s\n' "$FLUTTER_ROOT" "$ANDROID_HOME" > local.properties
  wrapper=gradle/wrapper/gradle-wrapper.properties
  cp "$wrapper" "$TRAFARCH_GRADLE_SEED/"
  # Pin the mirror download against the upstream Gradle 9.7.1 binary digest.
  grep -q '^distributionUrl=.*/gradle-9\.7\.1-bin\.zip[[:space:]]*$' "$wrapper"
  printf '\ndistributionSha256Sum=acd53f1edaf02f1a8ff99879f8a34b302661a057d9b063ae9e35b552f804d20a\n' >> "$wrapper"
  bash gradlew --no-daemon --max-workers=16 --console=plain :app:trafArchWarmPublicDependencies
)

# Never export an entire Gradle home, project outputs, or coordination files.
mkdir "$TRAFARCH_GRADLE_SEED/wrapper"
mv "$GRADLE_USER_HOME/wrapper/dists" "$TRAFARCH_GRADLE_SEED/wrapper/"
mv "$GRADLE_USER_HOME/caches/modules-2" "$TRAFARCH_GRADLE_SEED/caches/"
# Gradle 9.7.1 stores checksum -> checksum lookups for public plugin JARs.
# The prewarm daemon has exited. Keep neither path-based fileHashes.bin nor
# locks, execution history, signing inputs or FileSystemWatching state.
for index in kotlinDslCompileAvoidanceClasspathHashCache.bin resourceHashesCache.bin; do
  source_index="$GRADLE_USER_HOME/caches/9.7.1/fileHashes/$index"
  if [[ -s "$source_index" ]]; then
    install -Dm644 "$source_index" "$TRAFARCH_GRADLE_SEED/classpath/9.7.1/$index"
  fi
done
find "$TRAFARCH_GRADLE_SEED" -type f \( -name '*.lock' -o -name '*.lck' -o -name gc.properties \) -delete
