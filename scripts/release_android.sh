#!/usr/bin/env bash
# Re-sign the checked release-mode APKs without exposing keys to Gradle.
set -euo pipefail
cd build/release/android-debug-signed
if [[ -z ${ANDROID_KEYSTORE_BASE64:-} && -z ${ANDROID_KEY_ALIAS:-} &&
      -z ${ANDROID_STORE_PASSWORD:-} && -z ${ANDROID_KEY_PASSWORD:-} ]]; then
  echo "::notice::Android signing unconfigured. Keeping test APKs in Actions only."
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
  verification=$("$signer" verify --verbose --print-certs "$output")
  printf '%s\n' "$verification"
  # New updates must be installable over the first signed public release.
  expected=eab4c1ead5665447060aa6c95e2005e52e0645d8331943542fd7ae5ff667723d
  # Build Tools versions label the certificate as "Signer #1" or "V3.0 Signer".
  actual=$(awk '/certificate SHA-256 digest:/ {print tolower($NF)}' <<< "$verification" | sort -u)
  if [[ "$actual" != "$expected" ]]; then
    echo "::error::Unexpected Android signing certificate."
    exit 1
  fi
done
