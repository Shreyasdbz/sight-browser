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

The native pass used an arm64 Debug build on a `VirtualMac2,1` with an Apple M4 Pro virtual CPU, 12 vCPUs, 16 GiB RAM, macOS 26.6.2 (25G83), and Xcode 27.0 (27A266a). The Xcode build was unsigned. The desktop run used an ad hoc signature and a disposable bundle ID and session directory. Chrome 154.0.8037.93 used a disposable profile.

The comparison fixture at `http://127.0.0.1:8776/` used a synthetic sign-in form, plain and rich text editors, a React 18.3.1 component, a Redux 4.2.1 counter, and a known advertising request. The verification session includes the exact fixture HTML. Serve it as `index.html` with the `umd/react.development.js`, `umd/react-dom.development.js`, and `dist/redux.js` files from those package versions alongside it, using `python3 -m http.server --bind 127.0.0.1 8776`. Reload after changing access or toggling an extension to restart the fixture scripts.

Sight's Store request used `prodversion=159.0.8154.34` for package selection and `Sight` as its user agent. Google's endpoint returned HTTP 204 for 1Password and Bitwarden under the original `131.0.0.0` selection. Both installed after the selection update. Grammarly's 1024-bit developer key initially failed verification. It installed once Sight verified both its matching developer proof and the pinned Store publisher proof. The first Xcode build also needed a linkage fix to use CryptoKit for SHA-256 and ECDSA on macOS.

All seven matching versions came from the live Chrome Web Store. The workflow comparisons used Sight at `aecece2ea7b6efc0d010c98ccd07cf2ac5250424` and Chrome. Sight reused the disposable profile across native builds. The Store IDs link to the verified source. Ratings describe each core workflow. The password-manager checks used a disposable sign-in page and signed-out extension UI.

| Extension and Store ID | Version | Relevant APIs declared by the package | Sight | Chrome comparison |
| --- | --- | --- | --- | --- |
| 1Password [aeblfdkhhhdcdjpifhhbdiojplfjncoa](https://chromewebstore.google.com/detail/aeblfdkhhhdcdjpifhhbdiojplfjncoa) | `8.12.46.29` | Service worker, scripting, storage, native messaging | **Broken.** The action opens a blank or loading popup. The popup and fill workflow could not be exercised. | Signed-out setup rendered. Vault unlock, pairing, and authenticated fill were outside this check. |
| Bitwarden [nngceckbapebfimnlniiiahkandclblb](https://chromewebstore.google.com/detail/nngceckbapebfimnlniiiahkandclblb) | `2026.11.0` | Service worker, scripting, storage, offscreen documents, side panel, optional native messaging | **Broken.** The popup was still spinning after 17 seconds. The popup and fill workflow could not be exercised. | Signed-out setup rendered. Authenticated fill was outside this check. |
| uBlock Origin Lite [ddkjiahejlhfcafbddmgiahcphecmpfh](https://chromewebstore.google.com/detail/ddkjiahejlhfcafbddmgiahcphecmpfh) | `2026.1124.1811` | Service worker, declarative net request, scripting, offscreen documents, user scripts | **Works** on the tested request. Popup and dashboard opened. The request failed with filtering enabled and loaded with the extension disabled or with **No filtering** selected for the site. | Popup opened. The same request loaded with the extension enabled in the observed Chrome run. Blocking parity remains unverified. |
| Dark Reader [eimadpbcbfnmbkopoojfekhnkhdbieeh](https://chromewebstore.google.com/detail/eimadpbcbfnmbkopoojfekhnkhdbieeh) | `4.9.135` | Service worker, scripting, storage | **Works** for the tested styling workflow. Popup and welcome tab opened. Granting the fixture hostname darkened the page. Revocation and reload restored its original colors. Light mode persisted across quit and relaunch. | The popup toggle darkened the fixture and restored its original colors. |
| Grammarly [kbfnbcaeplbcioakkpcpgfkobkghlhen](https://chromewebstore.google.com/detail/kbfnbcaeplbcioakkpcpgfkobkghlhen) | `14.1351.0` | Service worker, scripting, storage, identity, side panel, offscreen documents | **Partial.** Its control appeared in the typed editor. Suggestions and the assistant did not open in the observed run. | Underlined four issues and opened a signed-out message. |
| React Developer Tools [fmkadmapgofadopljbjfkapdkoienihi](https://chromewebstore.google.com/detail/fmkadmapgofadopljbjfkapdkoienihi) | `8.0.0` | Service worker, scripting, tabs, `devtools_page` | **Broken.** The action reported that it could not detect React on the fixture. Component inspection was unavailable. | Detected React and showed the fixture’s `SyntheticCounter` component with state changing from `0` to `1` in the Components panel. |
| Redux DevTools [lmhkpmbekcpmknklioeibfkpmmfibljd](https://chromewebstore.google.com/detail/lmhkpmbekcpmknklioeibfkpmmfibljd) | `3.2.12` | Service worker, storage, `devtools_page` | **Broken.** The page bridge was present, but the popup reported **No store found**. Action and state inspection were unavailable. | Logged `INCREMENT` actions and showed count changing from `1` to `2`. |

WebKit reported background-content load failures during the vendor run. The logs did not identify the failing extensions, so the password-manager and Grammarly gaps remain unresolved between platform and Sight integration. Sight does not present Chrome extension developer panels, a platform and integration gap for React and Redux. The uBlock Chrome probe difference remains unexplained. No authenticated vendor workflows were tested. [#33](https://github.com/Shreyasdbz/sight-browser/issues/33)

## Native acceptance checks

| Check | Result |
| --- | --- |
| Live Store review, cancellation, approval and toolbar | **Pass.** All seven verified packages installed. On `224230f`, an encoded Japanese Dark Reader listing slug opened review with the extension ID, version, permissions, and host requests. Cancel left it uninstalled. Approval installed it, and the action popup and extension-requested welcome tab opened. |
| Keyboard and VoiceOver | **Pass** for the toolbar action. Keyboard focus reached Dark Reader. VoiceOver announced **Open Dark Reader extension action, button** and Control–Option–Space opened its popup. |
| Site grants | **Pass on `224230f`.** Dark Reader styled `127.0.0.1` when explicitly granted. The same fixture under `localhost` remained unstyled. Revoke followed by reload restored the original colors. The manager integration also checks that a grant excludes other schemes and subdomains. |
| Named profile isolation and private tabs | **Pass.** The named profile had no installed extensions before or after restart. Returning to Default restored its seven installations and Redux bridge. The private tab showed neither extension action controls nor the Redux bridge. |
| Options and lifecycle | **Pass.** The uBlock Origin Lite dashboard reopened with its saved URL and title after relaunch. Disable showed **Extension Page Unavailable** and retained the saved address. Re-enable restored the dashboard. Removing the extension via the native confirmation cleared that URL and title, including from the persisted session. Reinstalling restored the same version. |
| Stable tabs across Spaces and pin-home activation | **Automated.** The first-party manager integration checks object identity across Spaces and the active WebKit tab after pin-home. |
| Workspace export and import | **Automated.** A WebKit options tab exercises the export and import path through `BrowserController`. SightCore tests verify export omission and import sanitization without rejecting the workspace. The real file dialogs were outside the manual pass. |

## Local test gate

The unsigned arm64 build and full Xcode suite passed on `90fd3ef144bb9744189228a3e534352292727fc4` with **31 unit tests and 6 UI tests**. This revision uses the same app source as the desktop comparison. The extension tab regression now awaits WebKit's `tabs.create` result before checking that the background tab was created in the owning regular profile without stealing selection.

All **37 SightCore tests** passed on macOS. The repository coverage check reported **99.49%** (777/781 executable lines) and **100%** of changed executable lines (22/22) against `c5be39d`. Swift formatting and `git diff --check` passed. GitHub Actions was unavailable due to billing.

The macOS 26.6.2 automated gate passed. The vendor compatibility exit remains open with four broken workflows and one partial workflow. Exact macOS 15.4, signed release builds, authenticated vendor workflows, and a complete keyboard-only and VoiceOver pass of extension management remain unverified.
