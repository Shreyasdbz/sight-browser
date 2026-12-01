# Release and service deployment plan

## Desktop

1. Target macOS 15.4+ and Apple silicon only. Choose a unique bundle ID and confirm distribution channels; do not promise Intel or App Store distribution. Arrange access to the corresponding [MPL-2.0](../adr/0008-license.md) source for distributed builds.
2. On an approved macOS runner build the reviewed tagged commit with a pinned Xcode/Swift SDK. Keep dependency and build manifests and checksums. Keep Debug/test identities separate from the release. Qualify the signed app’s default workspace on two Macs using a dedicated QA iCloud Drive. Record the build, effective entitlements and the observed delivery in both directions.
3. Once Apple Developer access is available, sign Developer ID artifacts with hardened runtime and reviewed entitlements, [notarize with Apple](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), staple, and verify Gatekeeper on a clean Mac. Keep signing credentials in protected GitHub environments/approved secret storage, not runtime Railway variables.
4. Use signed, checksummed releases and a vetted verified update mechanism once selected. Canary first; test install, upgrade, rollback/recovery and data preservation. If the new schema is not backwards compatible, do not suggest installing an older binary over it; require export/recovery and a forward fix.
5. Publish compatibility limits, release notes, update/support policy and an agreed vulnerability reporting channel before public release. Never give an update or service the power to revoke offline browser use.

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
