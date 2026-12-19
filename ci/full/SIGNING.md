# Unsigned CI and local certificate signing

The full workflow is `.github/workflows/ios-full.yml`. It builds `MagpieFull`,
not the independent lightweight app defined by `project.yml`.

## Build and artifacts

- Relevant pushes on `port/upstream-ios-20261212` or `compat/ios15-full` build unsigned IPAs.
- If using a fork, enable GitHub Actions in the fork before pushing the branch.
- Manual dispatch accepts `bundle_id`, defaulting to `com.magpie.client`.
- Pushes use `com.magpie.client`. For another certificate/profile bundle ID,
  manually dispatch with that identifier; it is validated as a reverse-DNS string.
- `MAGPIE_BUNDLE_ID` is passed to the archive build. The manifest records the actual
  built Bundle ID and rejects a mismatch with the requested identifier.
- No signing job, signing secrets, Apple account login, certificate upload, or
  provisioning-profile upload exists in this new workflow.
- Only `MagpieFull-unsigned.ipa`, `SHA256SUMS`, and `build-manifest.json` are uploaded.
  No signed IPA, archive, keychain, certificate, profile, or raw build log is uploaded.
- The artifact name is explicitly unsigned. An unsigned IPA is not installable
  until the user signs it locally with valid Apple signing assets.
- No GitHub Release is created. Public repository unsigned artifacts may be
  downloaded by other users; they must never contain user credentials.

## Fixed toolchain and source contract

- `UPSTREAM_SHA` is a full immutable commit SHA for `yetone/magpie`.
  CI fetches and verifies it in `build/upstream`.
- `UPSTREAM_DIR=build/upstream ./CoreBridge/build.sh` builds both device and
  simulator slices and outputs `build/core/MagpieCore.xcframework`.
- XcodeGen 2.44.1 is built from commit
  `21ac9944b0ab546a07422dbed86f33dd2ebd76f8` with its committed SwiftPM lockfile.
- `xcodegen generate --spec project-full.yml` generates `MagpieFull.xcodeproj`.
  Scheme: `MagpieFull`; app target: `Magpie`; product: `Magpie.app`;
  unit test target: `MagpieTests`; UI test target: `MagpieUITests`.
- Xcode is fixed to `/Applications/Xcode_26.3.app/Contents/Developer` on `macos-15`,
  providing iOS 26 SDK support while the project still deploys to iOS 15.0.
  Missing Xcode fails instead of silently falling back to an older SDK.
- The exact Go version comes from the pinned upstream `go.mod`.
  `GOTOOLCHAIN=local` prevents automatic toolchain substitution.
- Actions are pinned to full commit SHAs; no checkout credential is persisted.
- `bash ci/test-ios.sh` is the main implementation's simulator test gate.
  Failure blocks unsigned packaging and upload. If no iOS 15 simulator is installed,
  `legacy15.json` explicitly reports `untested`; `REQUIRE_IOS15_RUNTIME=1` makes absence a failure.
  `python3 ci/full/deployment.py <ipa>` independently checks both executables and plists.

## Local signing

1. Check your profile's application identifier and choose the matching `bundle_id`
   when dispatching. The App ID Prefix is not necessarily the Apple Team ID.
2. Download the unsigned IPA and verify its SHA-256 against `SHA256SUMS`.
3. Use your trusted local signing tool with your own PKCS#12 certificate/private
   key, its password, and matching Apple provisioning profiles. Keep them local.
4. Development and Ad Hoc profiles normally require your device to be registered.
   An Enterprise profile must legitimately authorize your organization's use.
   App Store profiles are not intended for directly sideloading an IPA.
5. Sign both the app and embedded `MagpieShare.appex` (bundle identifier `${bundle_id}.share`).
   Both profiles need the same App Group (`group.com.magpie.client` by default) for the share inbox.
   A custom bundle ID alone does not change that App Group.
6. Install the locally signed IPA using a supported installer. Developer Mode and
   device trust may be required depending on signing type and installation method.

This workflow neither signs nor installs the app. Do not upload a locally signed
IPA back to public Actions artifacts: its embedded profile can contain device and
team metadata. Do not add certificate/profile repository secrets for this workflow.
Legacy workflows remain separate and may still run under their existing triggers.

## Validation

```sh
actionlint -oneline .github/workflows/ios-full.yml
bash -n ci/full/prepare.sh ci/full/package.sh
python3 -m py_compile ci/full/manifest.py
```

Static checks do not establish that the macOS build or a real-device install has
succeeded. The first actual Actions run must compile the core, pass the parent-owned
test gate, archive, and validate the unsigned artifact.
