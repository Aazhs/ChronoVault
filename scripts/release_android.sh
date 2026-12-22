#!/usr/bin/env bash
# Re-sign the checked release-mode APKs without exposing keys to Gradle.
set -euo pipefail
cd build/release/android-debug-signed
if [[ -z ${ANDROID_KEYSTORE_BASE64:-} && -z ${ANDROID_KEY_ALIAS:-} &&
      -z ${ANDROID_STORE_PASSWORD:-} && -z ${ANDROID_KEY_PASSWORD:-} ]]; then
  for abi in armeabi-v7a arm64-v8a x86_64; do
    cp "chronovault-android-$abi-release-debug-signed.apk" \
      "chronovault-android-$abi.apk"
  done
  echo "::notice::Android production signing unconfigured. Publishing debug-signed APKs for testing."
  exit 0
fi
: "${ANDROID_KEYSTORE_BASE64:?}" "${ANDROID_KEY_ALIAS:?}" "${ANDROID_STORE_PASSWORD:?}" "${ANDROID_KEY_PASSWORD:?}"
signer="$ANDROID_HOME/build-tools/36.0.0/apksigner"
store=$(mktemp)
trap 'rm -f "$store"' EXIT
printf '%s' "$ANDROID_KEYSTORE_BASE64" | base64 --decode > "$store"
unset ANDROID_KEYSTORE_BASE64
for abi in armeabi-v7a arm64-v8a x86_64; do
  output="chronovault-android-$abi.apk"
  "$signer" sign --ks "$store" --ks-key-alias "$ANDROID_KEY_ALIAS" \
    --ks-pass env:ANDROID_STORE_PASSWORD --key-pass env:ANDROID_KEY_PASSWORD \
    --v4-signing-enabled false --out "$output" "chronovault-android-$abi-release-debug-signed.apk"
  "$signer" verify --verbose --print-certs "$output"
done
