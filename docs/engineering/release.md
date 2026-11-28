# Release and service deployment plan

## Desktop

1. Target macOS 15.4+ and Apple silicon only. Choose a unique bundle ID and confirm distribution channels; do not promise Intel or App Store distribution. Arrange access to the corresponding [MPL-2.0](../adr/0008-license.md) source for distributed builds.
2. On an approved macOS runner build the reviewed tagged commit with a pinned Xcode/Swift SDK. Keep dependency and build manifests and checksums. Debug/test bundles use distinct IDs and development iCloud; unsigned/ad-hoc builds do not prove entitlements work.
3. Once Apple Developer access is available, sign Developer ID artifacts with hardened runtime and reviewed entitlements, [notarize with Apple](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), staple, and verify Gatekeeper on a clean Mac. Keep signing credentials in protected GitHub environments/approved secret storage, not runtime Railway variables.
4. Use signed, checksummed releases and a vetted verified update mechanism once selected. Canary first; test install, upgrade, rollback/recovery and data preservation. If the new schema is not backwards compatible, do not suggest installing an older binary over it; require export/recovery and a forward fix.
5. Publish compatibility limits, release notes, update/support policy and an agreed vulnerability reporting channel before public release. Never give an update or service the power to revoke offline browser use.

## Railway

- Verify the intended workspace and billing policy with the maintainer. [Railway pricing](https://docs.railway.com/pricing) limits free usage; no promise of unlimited or perpetually free hosting. Separate staging and production and limit tokens to the necessary project/environment (or workspace for initial provisioning).
- After iCloud-first continuity, plan the marketing site (`apps/web-site`) and hosted sync (`apps/service-sync`) in a later Railway phase. The first approved site deploy does not require the sync ingress or database; provision sync only after the [sync ADR](../adr/0004-sync.md) gates. Release downloads can remain on GitHub Releases. Use provisioned Railway service variables for runtime secrets, references for private connection strings, and non-secret examples in repo. Keep deployment/signing CI credentials in approved secret stores, not app bundles.
- Before production: version builds/config, pin the runtime, validate health/readiness and domain/TLS in staging, establish resource limits, budgets and alert ownership, run smoke and rollback drills. If storing state, validate migration reversibility/forward recovery, backups and restore; collect redacted structured metrics only. Production promotion follows approval and checks, not automatic first deploy.
- Local app state, export, and optional service shutdown must be tested independently. Website and sync may be fully deployed to Railway; the native app is installed on the user’s Mac, not hosted there.

**Current state:** The maintainer confirmed the account token works for Railway project listing. There is no Sight infrastructure or approved deployment. Confirm the target workspace and billing policy before creating resources.

## macOS app icon

Open [SightIcon.icon](../../apps/macos/Sight/SightIcon.icon) in Apple Icon Composer to edit the shipping artwork. The three transparent layers come from the director’s `SightLogo.pxd`. They retain the original 1024-point composition and combine over a pearl background in the default appearance and an ink background in dark mode. Icon Composer supplies the tinted appearances.

After changing the Composer document, run `tools/render-macos-icon` on a Mac with Icon Composer in the selected Xcode. Commit the regenerated `SightIcon.icns` with the document so builds using the macOS 15 SDK receive the updated icon.
