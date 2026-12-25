#!/bin/sh
# Verify the release APK signature and expected publisher certificate.
# Usage: verify-release.sh path/to/app-release.apk [expected-sha256-fingerprint]
set -eu
APK=${1:?usage: verify-release.sh APK [CERT_SHA256]}
EXPECTED=${2:-5367d369d1ef5ecd2bba341dbbc5db9fa78a81bedfd6900fe22f5e23ade2cfc2}
if [ -n "${APKSIGNER:-}" ]; then
  :
elif [ -n "${ANDROID_SDK_ROOT:-}" ] && [ -d "$ANDROID_SDK_ROOT/build-tools" ]; then
  APKSIGNER=$(find "$ANDROID_SDK_ROOT/build-tools" -type f -name apksigner | sort -V | tail -n 1)
else
  APKSIGNER=$(command -v apksigner || true)
fi
[ -n "$APKSIGNER" ] && [ -x "$APKSIGNER" ] || { echo "apksigner not found" >&2; exit 1; }
OUT=$("$APKSIGNER" verify --verbose --print-certs "$APK" | tr -d '\r')
printf '%s\n' "$OUT"
printf '%s\n' "$OUT" | grep -qx 'Verifies' || { echo "APK signature did not verify" >&2; exit 1; }
ACTUAL=$(printf '%s\n' "$OUT" | awk '/Signer #1 certificate SHA-256 digest:/{print $NF; exit}' | tr -d ':' | tr 'A-F' 'a-f')
NORM=$(printf '%s' "$EXPECTED" | tr -d ':' | tr 'A-F' 'a-f')
[ -n "$ACTUAL" ] || { echo "no signer SHA-256 digest found" >&2; exit 1; }
[ "$ACTUAL" = "$NORM" ] || { echo "unexpected release certificate: $ACTUAL" >&2; exit 1; }
echo "Release certificate SHA-256 matches: $ACTUAL"
sha256sum "$APK"
