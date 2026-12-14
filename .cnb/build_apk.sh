#!/usr/bin/env bash
set +x
set -euo pipefail
cd -- "$(dirname -- "$0")/.."

if [[ $# != 1 || ( $1 != split && $1 != universal && $1 != all ) ]]; then
  echo "Usage: bash .cnb/build_apk.sh split|universal|all" >&2
  exit 2
fi
: "${KEYSTORE_JKS_BASE64:?Missing KEYSTORE_JKS_BASE64}"
: "${KEY_PROPERTIES_BASE64:?Missing KEY_PROPERTIES_BASE64}"
: "${GOOGLE_SERVICES_BASE64:?Missing GOOGLE_SERVICES_BASE64}"

signing_dir=$(mktemp -d)
google_services=android/app/google-services.json
cleanup() {
  if [[ "$google_services" -ef "$signing_dir/google-services.json" ]]; then
    rm -f -- "$google_services"
  fi
  rm -rf -- "$signing_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export TRAFARCH_SIGNING_PROPERTIES="$signing_dir/key.properties"
(
  umask 077
  printf '%s' "$KEYSTORE_JKS_BASE64" | tr -d '[:space:]' | base64 --decode > "$signing_dir/upload-keystore.jks"
  printf '%s' "$KEY_PROPERTIES_BASE64" | tr -d '[:space:]' | base64 --decode > "$TRAFARCH_SIGNING_PROPERTIES"
  printf '%s' "$GOOGLE_SERVICES_BASE64" | tr -d '[:space:]' | base64 --decode > "$signing_dir/google-services.json"
  # Java Properties uses the last definition. A blank line ends any continuation.
  printf '\n\nstoreFile=upload-keystore.jks\n' >> "$TRAFARCH_SIGNING_PROPERTIES"
)
unset KEYSTORE_JKS_BASE64 KEY_PROPERTIES_BASE64 GOOGLE_SERVICES_BASE64
if [[ ! -s "$signing_dir/google-services.json" ]]; then
  echo "GOOGLE_SERVICES_BASE64 decoded to an empty file" >&2
  exit 1
fi
# Let Gradle discover the temporary config without replacing a developer's local file.
ln -sT -- "$signing_dir/google-services.json" "$google_services"

python3 .cnb/build_apk.py "$1"
