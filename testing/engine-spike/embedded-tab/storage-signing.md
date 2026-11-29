# Signing the Chromium storage qualification pair

Use a fresh, dedicated macOS test account on the qualification host with synthetic data. The qualification bundle has Sight’s shipping identifier, `com.sightbrowser.Sight`. The regular three-argument build produces `org.sightbrowser.ChromiumStudy` with mock Safe Storage. [Embedded-tab build prerequisites](../../../docs/research/chromium.md)

From each reviewed source revision, assemble a candidate using the intended Apple Developer Team ID and a new output directory. The Team ID is public and pins the signing check in the bridge. Assembly uses local ad hoc signatures. Move the bundles to the authorized signing workflow before attempting the real-store test.

```sh
testing/engine-spike/embedded-tab/build.sh --storage-qualification "$TEAM_ID" \
  "$CEF_SDK" "$CEF_CLIENT_APP" "$BUILD_DIRECTORY"
```

Use candidates with the same storage layout version for the replacement and rollback test.

Assign distinct `CFBundleVersion` values to the first build and its replacement before final signing. When the two source revisions share a build number, the signing workflow can set its assigned number on each staged copy.

```sh
plutil -replace CFBundleVersion -string "$QUALIFICATION_BUILD_NUMBER" \
  "$BUILD_DIRECTORY/StorageQualification.app/Contents/Info.plist"
```

Sign both `StorageQualification.app` builds with the same intended Developer ID Application identity. Use the release signing configuration for each executable’s hardened runtime and role-specific entitlements. Sign embedded libraries, frameworks and helper bundles from the inside out, then sign the outer app. [Apple’s distribution signing guide](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac/)

Before installation, verify each final bundle and record its identifier, Team ID, designated requirement and code directory hash. The builds should have different code hashes and satisfy the same designated requirement. This distinguishes replacing the signed application from relaunching an identical copy. [Apple’s guide to code requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)

```sh
codesign --verify --deep --strict --verbose=2 "$SIGNED_APP"
codesign --display --verbose=4 --requirements - "$SIGNED_APP"
```

In the dedicated test account, run the harness with both signed candidates. It checks the pair’s signatures, build numbers and code hashes, installs each in turn at its test path, and keeps the synthetic profile through the replacement. Record any prompts with the results. [Safe Storage qualification gate](https://github.com/Shreyasdbz/sight-browser/issues/97)

```sh
python3 testing/engine-spike/embedded-tab/check-storage.py \
  --qualify-keychain --replacement "$SIGNED_REPLACEMENT" "$SIGNED_FIRST_BUILD"
```
