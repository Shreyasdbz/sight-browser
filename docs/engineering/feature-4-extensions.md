# Feature 4 extension verification

This branch prepares an offline Store listing identity boundary and a public WebKit fixture path. It does not download or install Store packages, expose an unpacked loader, or enable a WebExtension controller in the production app. The Store install and update path and all seven vendor workflows remain release gates under [ADR 0003](../adr/0003-extensions.md).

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
  CODE_SIGNING_ALLOWED=NO test
```

Run the fixture on macOS 15.4 and the current supported macOS, then run the rest of the Sight unit and UI suites. The fixture uses a temporary, first-party MV3 manifest, a nonpersistent controller and a DOM marker on loopback content. It checks default denial, an explicit grant, loss of access on a fresh navigation after revocation, private and unconfigured profile exclusion, and context unload. It does not test live removal of already-injected scripts, persistent extension settings, arbitrary ports, tab/window adapters, popup presentation, or service-worker lifecycles. Those remain part of [#31](https://github.com/Shreyasdbz/sight-browser/issues/31) and [#32](https://github.com/Shreyasdbz/sight-browser/issues/32).

## Launch workflow matrix

Do not fetch third-party packages until the [Store and publisher policy gate](../adr/0003-extensions.md#store-distribution-decision-pending) is resolved. Once approved, run with disposable accounts, fixture pages and no real vault or browsing data. Compare against Chrome using the same extension version and fixture.

| Extension | Required native result | Status |
| --- | --- | --- |
| 1Password | Unlock a test vault, fill a fixture form and verify vendor-supported pairing where required. | Not run |
| Bitwarden | Unlock and fill on a granted origin; deny after revocation. | Not run |
| uBlock Origin Lite | Block known fixture requests; verify a site exemption. | Not run |
| Dark Reader | Toggle fixture styling; verify persistence and isolation. | Not run |
| Grammarly | Apply a suggestion in a non-sensitive editor; deny after revocation. | Not run |
| React Developer Tools | Inspect a fixture component tree in a supported developer panel. | Not run |
| Redux DevTools | Inspect fixture action and state changes. | Not run |

For each result, record app SHA, OS build, extension ID/version, verified source, relevant APIs, install/update/disable/revoke results, and the Chrome comparison. Classify blockers as policy, vendor, platform, or Sight integration. [#33](https://github.com/Shreyasdbz/sight-browser/issues/33) tracks native evidence and escalation.
