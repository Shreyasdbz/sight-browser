# Feature 4 extension verification

Regular profiles use separate WebKit extension controllers and package storage. Open **Manage Extensions**, paste a Chrome Web Store listing URL, and choose **Fetch for Review**. This fetches a CRX3 from Google's public endpoint and verifies the package and requested ID before review. Approve the required capabilities to load it. Use **Allow Access to This Site** or the **Granted Sites** list to manage each extension's scheme-and-host grants; after revocation, reload to clear previously injected page changes. Private tabs have no WebExtension controller. **Load Unpacked Folder** is debug-only and does not restore an installation across profile switches or restarts. Background updates are deferred to [#34](https://github.com/Shreyasdbz/sight-browser/issues/34); see [ADR 0003](../adr/0003-extensions.md) for the Store decision and risks.

## First-party runtime fixture

On Apple silicon, start the [loopback fixture server](../../tools/serve-browser-fixtures.py) from the repository root in a separate terminal:

```sh
python3 tools/serve-browser-fixtures.py
```

In another terminal, run:

```sh
xcodebuild -project apps/macos/Sight.xcodeproj -scheme Sight \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
  -only-testing:SightTests/BrowserControllerTests/testExtensionFixtureGrantsAndRevokesAccessWithoutSharingWithPrivateOrNamedProfiles \
  -only-testing:SightTests/BrowserControllerTests/testExtensionManagerRequiresReviewAndKeepsUnpackedInstallProfileLocal \
  CODE_SIGNING_ALLOWED=NO test
```

Run the fixture on macOS 15.4 and the current supported macOS, then run the rest of the Sight unit and UI suites. The fixture uses a temporary, first-party MV3 manifest, a nonpersistent controller and a DOM marker on loopback content. It checks default denial, an explicit grant, loss of access on a fresh navigation after revocation, private and unconfigured profile exclusion, and context unload. It does not test live removal of already-injected scripts, persistent extension settings, arbitrary ports, tab/window adapters, popup presentation, or service-worker lifecycles. Those remain part of [#31](https://github.com/Shreyasdbz/sight-browser/issues/31) and [#32](https://github.com/Shreyasdbz/sight-browser/issues/32).

## Launch workflow matrix

Use disposable accounts, fixture pages and no real vault or browsing data. On macOS 15.4 and current supported macOS, verify fetch, review cancellation and approval, toolbar and popup interaction, site grant and revoke, profile isolation after restart, and disable/re-enable/remove. Compare against Chrome using the same exact extension version and fixture; do not reuse an earlier result for a newer Store version.

| Extension | Required native result | Exact version tested | Status |
| --- | --- | --- | --- |
| 1Password | Unlock a test vault, fill a fixture form and verify vendor-supported pairing where required. | — | Not run |
| Bitwarden | Unlock and fill on a granted origin; deny after revocation. | — | Not run |
| uBlock Origin Lite | Block known fixture requests; verify a site exemption. | — | Not run |
| Dark Reader | Toggle fixture styling; verify persistence and isolation. | — | Not run |
| Grammarly | Apply a suggestion in a non-sensitive editor; deny after revocation. | — | Not run |
| React Developer Tools | Inspect a fixture component tree in a supported developer panel. | — | Not run |
| Redux DevTools | Inspect fixture action and state changes. | — | Not run |

For each result, record app SHA, OS build, extension ID/version, verified source, relevant APIs, install/disable/remove/revoke results, and the Chrome comparison. Classify blockers as policy, vendor, platform, or Sight integration. [#33](https://github.com/Shreyasdbz/sight-browser/issues/33) tracks native evidence and escalation.
