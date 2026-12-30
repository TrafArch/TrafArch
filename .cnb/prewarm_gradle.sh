#!/usr/bin/env bash
# The toolchain layer has no pubspec, plugins, app build script or sources.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
: "${TRAFARCH_GRADLE_SEED:?}" "${ANDROID_HOME:?}" "${FLUTTER_ROOT:?}"
export GRADLE_USER_HOME="$PWD/.seed-gradle"
mkdir -p android/app "$TRAFARCH_GRADLE_SEED/wrapper" "$GRADLE_USER_HOME/init.d"
cp .cnb/gradle-repositories.init.gradle "$GRADLE_USER_HOME/init.d/trafarch-repositories.init.gradle"
(
  cd android
  printf 'flutter.sdk=%s\nsdk.dir=%s\n' "$FLUTTER_ROOT" "$ANDROID_HOME" > local.properties
  wrapper=gradle/wrapper/gradle-wrapper.properties
  cp "$wrapper" "$TRAFARCH_GRADLE_SEED/"
  grep -q '^distributionUrl=.*/gradle-9\.7\.1-bin\.zip[[:space:]]*$' "$wrapper"
  printf '\ndistributionSha256Sum=acd53f1edaf02f1a8ff99879f8a34b302661a057d9b063ae9e35b552f804d20a\n' >> "$wrapper"
  # Resolve the locked AGP and Kotlin plugins with an empty app project.
  bash gradlew --no-daemon --build-cache --max-workers=32 --console=plain --info help > ../tools.log
)
mv "$GRADLE_USER_HOME/wrapper/dists" "$TRAFARCH_GRADLE_SEED/wrapper/"
find "$TRAFARCH_GRADLE_SEED/wrapper" -type f \( -name '*.lock' -o -name '*.lck' -o -name gc.properties \) -delete
python3 .cnb/gradle_seed.py collect "$GRADLE_USER_HOME" "$TRAFARCH_GRADLE_SEED" tools.log
