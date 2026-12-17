#!/usr/bin/env bash
set +x
set -euo pipefail
original="$(dirname -- "$0")/.gradlew-cnb-original"

# Only the pinned Flutter CLI's release invocation is eligible. Never forward
# arbitrary tasks, exclusions or a dry run into the extra native pass.
if [[ ${CNB_EVENT:-} == push && ${APK_MODE:-} == all && ${TRAFARCH_EARLY_KERNEL:-} == 1 &&
      $# -gt 0 && ${!#} == assembleRelease ]]; then
  options=("${@:1:$#-1}")
  for option in "${options[@]}"; do
    case "$option" in -q|-P*) ;; *) exec "$original" "$@" ;; esac
  done
  : > "${GRADLE_USER_HOME:?}/trafarch-native-timing"
  TRAFARCH_NATIVE_PHASE=warm "$original" "${options[@]}" \
    -x :app:copyFlutterAssetsRelease -x :app:compileFlutterBuildRelease :trafArchWarmRelease
  export TRAFARCH_NATIVE_PHASE=verify
fi

# The actual build still receives every original argument, without exclusions.
exec "$original" "$@"
