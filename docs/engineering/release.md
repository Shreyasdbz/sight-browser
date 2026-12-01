# Release and service deployment plan

## Desktop

1. Target macOS 15.4+ and Apple silicon only. The release bundle is `com.sightbrowser.mac`. Debug uses `com.sightbrowser.Sight`. Internal TestFlight is the beta channel. Arrange access to the corresponding [MPL-2.0](../adr/0008-license.md) source for distributed builds.
2. On an approved macOS runner build the reviewed tagged commit with a pinned Xcode/Swift SDK. Keep dependency and build manifests and checksums. Keep Debug/test identities separate from the release. Qualify the signed app’s default workspace on two Macs using a dedicated QA iCloud Drive. Record the build, effective entitlements and the observed delivery in both directions.
3. Sign Developer ID artifacts with hardened runtime and reviewed entitlements, [notarize with Apple](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), staple, and verify Gatekeeper on a clean Mac. Keep signing credentials in protected GitHub environments/approved secret storage, not runtime Railway variables.
4. Use signed, checksummed releases and a vetted verified update mechanism once selected. Canary first; test install, upgrade, rollback/recovery and data preservation. If the new schema is not backwards compatible, do not suggest installing an older binary over it; require export/recovery and a forward fix.
5. Publish compatibility limits, release notes, update/support policy and an agreed vulnerability reporting channel before public release. Never give an update or service the power to revoke offline browser use.

### Internal macOS TestFlight

Use the maintainer’s personal Apple Developer team `8WH4G9YJ2J`. Xcode’s signed-in account can provision, archive and export on the release Mac. The signing private keys belong in the macOS Keychain. Hosted Linux and macOS CI build and test without access to release credentials.

From a clean reviewed revision, set `BUILD_NUMBER` above the highest previously uploaded macOS build, across all marketing versions. Set `OUTPUT` to a new directory outside the checkout. These commands create a local package for inspection.

```sh
tools/xcodebuild-sight -configuration Release -destination 'generic/platform=macOS' \
  -archivePath "${OUTPUT:?}/Sight.xcarchive" -allowProvisioningUpdates \
  ARCHS=arm64 DEVELOPMENT_TEAM=8WH4G9YJ2J CURRENT_PROJECT_VERSION="${BUILD_NUMBER:?}" \
  SIGHT_RELEASE_ENTITLEMENTS=Distribution/TestFlight.entitlements archive
xcodebuild -exportArchive -allowProvisioningUpdates -archivePath "$OUTPUT/Sight.xcarchive" \
  -exportPath "$OUTPUT/export" -exportOptionsPlist apps/macos/Distribution/ExportInternal.plist
pkgutil --expand-full "$OUTPUT/export/Sight.pkg" "$OUTPUT/expanded"
app="$OUTPUT/expanded/com.sightbrowser.mac.pkg/Payload/Sight.app"
pkgutil --check-signature "$OUTPUT/export/Sight.pkg"
codesign --verify --deep --strict "$app"
codesign -dvv --entitlements :- "$app"
security cms -D -i "$app/Contents/embedded.provisionprofile" \
  | plutil -extract 'Entitlements.com\.apple\.application-identifier' raw -
lipo -archs "$app/Contents/MacOS/Sight"
shasum -a 256 "$OUTPUT/export/Sight.pkg"
```

Check for Apple Distribution, team `8WH4G9YJ2J`, profile application identifier `8WH4G9YJ2J.com.sightbrowser.mac`, arm64, the intended version/build, the app’s privacy manifest, and the entitlements in [the TestFlight configuration](../../apps/macos/Distribution/TestFlight.entitlements). The sandbox uses outgoing connections and user-selected files. Camera and microphone remain subject to system permission and Sight’s site controls. Exercise these paths and offline export/restore on a dedicated QA account. Record the selected workspace’s behavior after relaunch and the separate [two-Mac iCloud qualification](https://github.com/Shreyasdbz/sight-browser/issues/107).

For delivery, copy the export plist to the output directory and set its `destination` to `upload`. Repeat the export with the same archive and that copy. The plist restricts the build to internal testing and preserves the selected build number. The App Store Connect record must match the macOS bundle ID. Record the source revision, package digest, Apple processing result, internal group availability and installed-build smoke in [the first checkpoint](https://github.com/Shreyasdbz/sight-browser/issues/211). Public Developer ID releases follow the Desktop gates above.

## Railway

- Verify the intended workspace and billing policy with the maintainer. [Railway pricing](https://docs.railway.com/pricing) limits free usage; no promise of unlimited or perpetually free hosting. Separate staging and production and limit tokens to the necessary project/environment (or workspace for initial provisioning).
- Stage the marketing site (`apps/web-site`) independently. The [workspace folder](../adr/0010-workspace-folder.md) uses the user’s file provider. Release downloads can remain on GitHub Releases. Use provisioned Railway service variables for runtime secrets, references for private connection strings, and non-secret examples in repo. Keep deployment/signing CI credentials in approved secret stores, not app bundles.
- Before production: version builds/config, pin the runtime, validate health/readiness and domain/TLS in staging, establish resource limits, budgets and alert ownership, run smoke and rollback drills. If storing state, validate migration reversibility/forward recovery, backups and restore; collect redacted structured metrics only. Production promotion follows approval and checks, not automatic first deploy.
- Local app state, export, and optional service shutdown must be tested independently. The website can deploy to Railway. The native app and its folder integration run on the user’s Mac.

**Current state:** The maintainer confirmed the account token works for Railway project listing. There is no Sight infrastructure or approved deployment. Confirm the target workspace and billing policy before creating resources.

### Website preview

From the repository root, build the same container Railway will use. While it runs, open the home page and check the health endpoint from another terminal.

```sh
docker build -t sight-web-site apps/web-site
docker run --rm -e PORT=8080 -p 127.0.0.1:8080:8080 sight-web-site
curl --fail http://127.0.0.1:8080/
curl --fail -H 'Host: healthcheck.railway.app' http://127.0.0.1:8080/health
```

In the Railway staging service, set **Root Directory** to `/apps/web-site` and **Railway Config File** to `/apps/web-site/railway.json`. The service uses Railway’s injected `PORT` and `/health` for readiness. Keep staging on the private network until the project is cleared for public access. The preview uses the existing Full Vertical engineering capture and the 64-pixel rendition of the macOS icon. Replace the capture and add the signed download when they are ready for publication. [Railway monorepo settings](https://docs.railway.com/deployments/monorepo) · [Railway health checks](https://docs.railway.com/deployments/healthchecks)

## macOS app icon

Edit the [Sight Icon Composer document](../../apps/macos/Sight/SightIcon.icon) to change the app mark. Based on the director’s original `SightLogo.pxd`, the revised artwork uses three independent 1024-pixel layers. The navy pupil sits in front of the grained blue iris. The yellow disc fades from translucent pale lemon to amber with fine grain. All three layers use the director’s glass, shadow and translucency settings. The pupil also uses refraction. The exposed background is pearl in the default appearance and slate in dark mode. Icon Composer supplies the tinted appearances.

After editing the document, run `tools/render-macos-icon` on a Mac with Icon Composer in the selected Xcode. Commit the document, `SightIcon.icns` for builds using the macOS 15 SDK, and `apps/web-site/public/sight-icon.png` for the masthead and favicon. The script exports the website image from the same 32-point, 2× rendition used by the ICNS.
