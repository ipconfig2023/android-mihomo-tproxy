# TProxy Controller release signing

The controller release is signed with an independent release key, never the Android debug key.

## Publisher certificate

- Subject: `CN=TProxy Controller Release, O=ipconfig2023, OU=Android, C=CN`
- Key: RSA 3072-bit, SHA256withRSA, validity 10000 days
- APK certificate SHA-256:
  `5367d369d1ef5ecd2bba341dbbc5db9fa78a81bedfd6900fe22f5e23ade2cfc2`
- Package: `dev.tproxy.controller`

The private keystore and its passwords are intentionally not in this repository. Keep a secure backup: future APK updates must be signed with the same certificate or Android will reject in-place upgrades.

## Local signed build

Create/export a PKCS#12 keystore outside the repository and set these process environment variables (never commit them):

```sh
TPROXY_RELEASE_STORE_FILE=/secure/path/tproxy-release.p12
TPROXY_RELEASE_STORE_PASSWORD=...
TPROXY_RELEASE_KEY_ALIAS=tproxy-controller
TPROXY_RELEASE_KEY_PASSWORD=...

cd controller-app
./gradlew --no-daemon clean assembleRelease
sh scripts/verify-release.sh app/build/outputs/apk/release/app-release.apk
sha256sum app/build/outputs/apk/release/app-release.apk
```

Without those four variables Gradle produces an unsigned release (`app-release-unsigned.apk`); it never falls back to `signingConfigs.debug`.

## CI injection

`ci/controller-release.yml` is the checked-in workflow template. A maintainer with a `workflow`-scoped credential must copy it to `.github/workflows/controller-release.yml` (and commit that path) before GitHub Actions runs it on `workflow_dispatch` or a `controller-v*` tag. Configure these repository secrets:

- `TPROXY_RELEASE_KEYSTORE_BASE64`: base64 of the PKCS#12 release keystore
- `TPROXY_RELEASE_STORE_PASSWORD`
- `TPROXY_RELEASE_KEY_ALIAS`
- `TPROXY_RELEASE_KEY_PASSWORD`

The workflow decodes the keystore to a 600 file under `RUNNER_TEMP`, injects it into Gradle via environment variables, runs `clean assembleRelease`, executes `apksigner verify --verbose --print-certs`, checks the signer certificate SHA-256 equals the publisher fingerprint in `scripts/verify-release.sh` and the workflow, and produces `SHA256SUMS` plus the signed APK as workflow artifacts. Secrets are never printed. The keystore is not persisted beyond the runner temp directory.

## Published artifact checks

```sh
apksigner verify --verbose --print-certs TProxyController-v1.1.0.apk
# Signer #1 certificate SHA-256 digest:
# 5367d369d1ef5ecd2bba341dbbc5db9fa78a81bedfd6900fe22f5e23ade2cfc2
sha256sum TProxyController-v1.1.0.apk
```
