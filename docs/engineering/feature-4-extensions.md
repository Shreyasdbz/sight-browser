# Feature 4 extension verification

Regular profiles use separate WebKit extension controllers and package storage. Open **Manage Extensions**, paste a Chrome Web Store listing URL, and choose **Fetch for Review**. This fetches a CRX3 from Google's public endpoint and verifies the package and requested ID before review. Approve the required capabilities to load it. Use **Allow Access to This Site** or the **Granted Sites** list to manage each extension's scheme-and-host grants; after revocation, reload to clear previously injected page changes. Private tabs have no WebExtension controller. **Load Unpacked Folder** is debug-only and does not restore an installation across profile switches or restarts. See [ADR 0003](../adr/0003-extensions.md) for the Store decision and risks.

## Verified update checks

In an enabled Store extension's management row, **Check for Update** requests and verifies the latest offered CRX3. Where an older install lacks a matching manifest key, **Review Reinstall…** asks the user to approve establishing the full pin; approval resets site grants. Review the versions and new permissions before accepting an update. **Roll Back** consumes the sole retained package without restoring revoked grants or reversing vendor data migrations. There is no background polling. A package that requests only specific paths on a host cannot receive a permanent site grant there. WebKit can apply such a grant to content scripts across the host. Both the outgoing and incoming packages must qualify for a whole-site grant before Sight carries existing consent forward.

On macOS 15.4 and current supported macOS, run the signed-fixture regression, then the full suite with the loopback server below:

```sh
tools/xcodebuild-sight \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
  -only-testing:SightTests/BrowserControllerTests/testVerifiedExtensionUpdateReviewRollbackAndInterruptedCheck \
  CODE_SIGNING_ALLOWED=NO test
```

In a disposable regular profile with a known-good older Store build, record the actual package manifest versions and independently check popup and options behavior before an update, after approval, after relaunch, and after rollback. Verify equal-version checks, review cancellation, re-enrollment with and without a matching stored key, and that broadened hosts stay off until granted. During a slow update, revoke access, disable, remove, switch profiles, and enter private browsing in separate trials; verify no stale approval or install appears. Confirm one rollback package after two approvals and no leftover staging after relaunch. For a forced termination before the active record commits, verify the old version still loads after restart. Do not claim that an extension's own storage migration can be undone. Record the tested versions, interrupt point and results under [#34](https://github.com/Shreyasdbz/sight-browser/issues/34).

On an Apple M5 Pro running macOS 27.2.1 (26B131) with Xcode 27.2 (27B52), all 34 native unit tests and all six UI journeys passed with the app and test sources at `7f0a4c8`. The new native regressions exercise signed fixture upgrades, rollback, interruption, review cancellation, failed persistence and whole-site grant retention. Two packages with the same human-readable label retain distinct numeric versions after restore and rollback. All 42 SightCore tests passed on macOS and in the CI workflow’s Swift 6.2.3 Jammy container. The Linux run covered 858/864 executable lines (99.31%) and 88/89 changed lines (98.88%).

The UI runner initially exited before connecting. The successful local run used a fresh DerivedData directory, a **build-for-testing** with `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual CODE_SIGNING_ALLOWED=YES CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`, then **test-without-building** with the generated `.xctestrun` and the two loopback fixtures. No system security settings changed. Exact macOS 15.4 remains a release qualification.

The review follow-up passed all 42 SightCore tests and both native updater tests on the same arm64 macOS 27.2.1 host. Two fixture releases share the display name `Stable`; the manager recovers numeric package version `2.0` from a legacy record and shows `1.0` after rollback. Portable fixtures independently exercise removal of match exclusions and globs on an already-declared host.

### Dark Reader update and rollback on macOS 27.2.1

The live Store offered Dark Reader **4.9.135**. Its historical **4.9.129** CRX3 from Google had SHA-256 `9dcb1bd6dcad43892ddc028ff65f982df3edba135a9a6445e4fa71671e37aa13`. Sight’s production CRX verifier checked the older package against the developer key pin from the live install. The test seeded only that verified older release into a disposable profile, then used the shipping manager controls in an isolated Debug build. The vendor popup provided an independent version check. The older release showed its ten-year anniversary and the newer one its twelve-year anniversary.

| Action | Observed in Sight |
| --- | --- |
| Check for an update and cancel | Review showed 4.9.129 → 4.9.135, with no changed permission declarations. Cancellation kept 4.9.129 active. |
| Force-quit during a second pending review | Relaunch opened 4.9.129. The unapproved update was inactive. |
| Approve the live offer and relaunch | The manager showed 4.9.135, its twelve-year popup opened, and the sole rollback target was 4.9.129. A fresh Store check reported the installed release was current. |
| Roll back, relaunch and check private browsing | The ten-year popup returned and the rollback slot was consumed. After relaunch the active manifest and install record both contained 4.9.129. Only the active resources and install record remained. The private tab exposed neither extension actions nor the manager. |

The vendor used the same resource for options and its popup. A separately opened options tab and process termination during the atomic write were outside the live check. The signed-fixture test injects a failed record write and verifies recovery. The broader vendor matrix and exact macOS 15.4 run remain open under [#11](https://github.com/Shreyasdbz/sight-browser/issues/11).

## First-party runtime fixture

On Apple silicon, start the [loopback fixture server](../../tools/serve-browser-fixtures.py) from the repository root in a separate terminal:

```sh
python3 tools/serve-browser-fixtures.py
```

In another terminal, run:

```sh
tools/xcodebuild-sight \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
 -only-testing:SightTests/BrowserControllerTests/testExtensionFixtureGrantsAndRevokesAccessWithoutSharingWithPrivateOrNamedProfiles \
 -only-testing:SightTests/BrowserControllerTests/testExtensionManagerRequiresReviewAndKeepsUnpackedInstallProfileLocal \
 -only-testing:SightTests/BrowserControllerTests/testSafariCompatibleUserAgentMatchesAcrossPagesPopupAndWorker \
  CODE_SIGNING_ALLOWED=NO test
```

Run the fixture on macOS 15.4 and the current supported macOS, then run the rest of the Sight unit and UI suites. The fixture uses a temporary, first-party MV3 manifest, a nonpersistent controller and a DOM marker on loopback content. It checks default denial, an explicit grant, loss of access on a fresh navigation after revocation, private and unconfigured profile exclusion, and context unload. It does not test live removal of already-injected scripts, persistent extension settings, arbitrary ports, tab/window adapters, popup presentation, or service-worker lifecycles. Those remain part of [#31](https://github.com/Shreyasdbz/sight-browser/issues/31) and [#32](https://github.com/Shreyasdbz/sight-browser/issues/32).

A separate first-party MV3 test reads `navigator.userAgent` from a regular page, a private page, an extension popup, and its service worker. It checks the Safari suffix, the named profile's website data store on the regular page and popup, and the absence of an extension controller on the private page.

## Launch workflow matrix

Use disposable accounts, fixture pages and no real vault or browsing data. On macOS 15.4 and current supported macOS, verify fetch, review cancellation and approval, toolbar and popup interaction, site grant and revoke, profile isolation after restart, and disable/re-enable/remove. Compare against Chrome using the same exact extension version and fixture; do not reuse an earlier result for a newer Store version.

The native pass used an arm64 Debug build on a `VirtualMac2,1` with an Apple M4 Pro virtual CPU, 12 vCPUs, 16 GiB RAM, macOS 26.6.2 (25G83), and Xcode 27.0 (27A266a). The Xcode build was unsigned. The desktop run used an ad hoc signature and a disposable bundle ID and session directory. Chrome 154.0.8037.93 used a disposable profile.

The comparison fixture at `http://127.0.0.1:8776/` used a synthetic sign-in form, plain and rich text editors, a React 18.3.1 component, a Redux 4.2.1 counter, and a known advertising request. The verification session includes the exact fixture HTML. Serve it as `index.html` with the `umd/react.development.js`, `umd/react-dom.development.js`, and `dist/redux.js` files from those package versions alongside it, using `python3 -m http.server --bind 127.0.0.1 8776`. Reload after changing access or toggling an extension to restart the fixture scripts.

Sight's Store request used `prodversion=159.0.8154.34` for package selection and `Sight` as its user agent. Google's endpoint returned HTTP 204 for 1Password and Bitwarden under the original `131.0.0.0` selection. Both installed after the selection update. Grammarly's 1024-bit developer key initially failed verification. It installed once Sight verified both its matching developer proof and the pinned Store publisher proof. The first Xcode build also needed a linkage fix to use CryptoKit for SHA-256 and ECDSA on macOS.

All seven matching versions came from the live Chrome Web Store. The initial workflow comparisons used Sight at `aecece2ea7b6efc0d010c98ccd07cf2ac5250424` and Chrome. Sight reused the disposable profile across the initial native builds. The Store IDs link to the verified source. Ratings describe each core workflow. The password-manager checks used a disposable sign-in page and signed-out extension UI.

The compatibility follow-up used the same macOS 26.6.2 VM with Safari 26.6.2 and WebKit framework `21624.5.1.11.3`. The uBlock Network retest used Chrome `158.0.8127.38` with the version below. Other Chrome results carry forward from the initial `154.0.8037.93` comparison.

| Extension and Store ID | Version | Relevant APIs declared by the package | Sight | Chrome comparison |
| --- | --- | --- | --- | --- |
| 1Password [aeblfdkhhhdcdjpifhhbdiojplfjncoa](https://chromewebstore.google.com/detail/aeblfdkhhhdcdjpifhhbdiojplfjncoa) | `8.12.46.29` | Service worker, scripting, storage, notifications, native messaging | **Broken.** The worker throws on `chrome.notifications.onClicked`. The signed-out popup stalls. | Signed-out setup rendered. Vault unlock, pairing, and authenticated fill were outside this check. |
| Bitwarden [nngceckbapebfimnlniiiahkandclblb](https://chromewebstore.google.com/detail/nngceckbapebfimnlniiiahkandclblb) | `2026.11.0` | Service worker, scripting, storage, notifications, offscreen documents, side panel, optional native messaging | **Broken.** The Safari-compatible user agent clears the null-device error. The signed-out popup still disconnects its runtime port after successful background preload. See the worker trace below. | Signed-out setup rendered. Authenticated fill was outside this check. |
| uBlock Origin Lite [ddkjiahejlhfcafbddmgiahcphecmpfh](https://chromewebstore.google.com/detail/ddkjiahejlhfcafbddmgiahcphecmpfh) | `2026.1124.1811` | Service worker, declarative net request, scripting, offscreen documents, user scripts | **Works** for the tested ad request. Popup and dashboard opened. Basic blocked the original request. **No filtering** let it load. | Basic and Complete redirected the request with HTTP 307 to uBlock's bundled stub, which returned HTTP 200. **No filtering** loaded the original script. |
| Dark Reader [eimadpbcbfnmbkopoojfekhnkhdbieeh](https://chromewebstore.google.com/detail/eimadpbcbfnmbkopoojfekhnkhdbieeh) | `4.9.135` | Service worker, scripting, storage | **Works** for the tested styling workflow. Popup and welcome tab opened. Granting the fixture hostname darkened the page. Revocation and reload restored its original colors. Light mode persisted across quit and relaunch. | The popup toggle darkened the fixture and restored its original colors. |
| Grammarly [kbfnbcaeplbcioakkpcpgfkobkghlhen](https://chromewebstore.google.com/detail/kbfnbcaeplbcioakkpcpgfkobkghlhen) | `14.1351.0` | Service worker, scripting, storage, identity, side panel, offscreen documents | **Partial.** The editor control appeared on both Sight builds. Inline suggestions and the assistant stayed unavailable, including with an explicit auth-host grant. | Underlined four issues and opened a signed-out message. |
| React Developer Tools [fmkadmapgofadopljbjfkapdkoienihi](https://chromewebstore.google.com/detail/fmkadmapgofadopljbjfkapdkoienihi) | `8.0.0` | Service worker, scripting, tabs, `devtools_page` | **Broken.** The action reported that it could not detect React on the fixture. Component inspection was unavailable. | Detected React and showed the fixture’s `SyntheticCounter` component with state changing from `0` to `1` in the Components panel. |
| Redux DevTools [lmhkpmbekcpmknklioeibfkpmmfibljd](https://chromewebstore.google.com/detail/lmhkpmbekcpmknklioeibfkpmmfibljd) | `3.2.12` | Service worker, storage, `devtools_page` | **Broken.** The page bridge was present, but the popup reported **No store found**. Action and state inspection were unavailable. | Logged `INCREMENT` actions and showed count changing from `1` to `2`. |

### Password managers

Both workers independently reported `WKWebExtensionContextErrorDomain` code 6 before the user-agent change. Their popups finished document load and had normal dimensions. 1Password measured about 600 × 450 points and Bitwarden about 480 × 600 points.

Bitwarden's device detection looks for ` Safari/` in `navigator.userAgent`. Sight now lets WebKit provide the base user agent and appends `Version/26 Safari/605.1.15` on the test Mac through the page and extension controller configurations. It uses the installed Safari bundle's major version. If the bundle version is unavailable, Sight uses Safari 18 on macOS 15 and the OS major on macOS 26 or later. In the updated signed-out popup, the original `this.device.toString` error disappeared and WASM initialized. WebKit then reported `No runtime.onConnect listeners found` followed by `The port is disconnected`.

The same build loaded Wikipedia and returned results for **WebKit browser engine**. On GitHub it loaded `octocat/Hello-World` and opened the README, which rendered **Hello World!**.

#### Bitwarden worker and runtime port

On macOS 26.6.2 (25G83), the signed Store package `2026.11.0` reproduced the disconnect at `bb0c2c5`, including when reopening the toolbar popup about 55 seconds after its first creation. An external diagnostic build awaited `WKWebExtensionContext.loadBackgroundContent` before invoking the normal toolbar action. WebKit reported success after 65 ms, and the popup still showed the same port errors and a spinner with zero input fields about 45 seconds later. The variant that waited another two seconds before invoking the action did not present a popup, so its port behavior could not be measured. A standalone WebKit host also reproduced the disconnect using the Store resources. A first-party MV3 worker registered `runtime.onConnect` and replied successfully to an extension-page port message on the same WebKit runtime.

Safari Web Inspector exposed the Bitwarden popup but did not list its service worker. A separate first-party MV3 diagnostic extension imported the byte-identical Store worker script and traced startup with the same Safari-compatible user agent. Two `runtime.onConnect` registrations occurred during construction, for local-backed session storage and task scheduling. The worker then emitted `Error: Notification clicked is not supported.` The source map locates this in the vendor's `UnsupportedSystemNotificationsService`. WebKit omits `chrome.notifications`, including `onClicked` and `onButtonClicked`, despite granting the manifest's `notifications` permission.

In that trace the worker continued through SDK initialization and migrations, then entered `IpcContentScriptManagerService.init()` and its server-configuration lookup. The final marker arrived 253 ms after worker entry, before observing that lookup complete or `BrowserForegroundIpcTransport.init()` register the listener for extension pages. The cause of the foreground IPC failure remains open. The diagnostic worker also lacked `chrome.offscreen`, including `Reason.LOCAL_STORAGE` and `createDocument`, which Bitwarden's MV3 storage fallback uses. The signed package was preserved.

#### 1Password notifications

For 1Password, a first-party MV3 extension declaring `notifications` confirmed `permissions.contains({permissions: ["notifications"]})` returned `true` while `chrome.notifications` and `browser.notifications` were `undefined` in the worker. The extension page also lacked `browser.notifications.onClicked`. The worker exposed the standard Web `Notification` constructor. The public macOS 27 SDK headers provide no `WKWebExtensionControllerDelegate` hook to implement the extension API or dispatch its events. The missing extension API is a platform gap in the tested WebKit build; other versions were not checked.

##### Apple Feedback draft

**Title** — `WKWebExtension` omits `chrome.notifications` and `chrome.offscreen` in MV3 service workers on macOS.

**Environment** — macOS 26.6.2 (25G83), Apple silicon, WebKit framework `21624.5.1.11.3`, Xcode 27.0 (27A266a).

**Steps** — Load a first-party MV3 extension that declares `notifications`, `offscreen`, and `storage` and has a service worker in a `WKWebExtensionController`. Record `WKWebExtension.requestedPermissions`, grant the returned permissions with `WKWebExtensionContext`, and load the background content. In the worker, check `browser.permissions.contains({permissions: ["notifications"]})` and the types of `chrome.notifications`, `chrome.notifications?.onClicked`, `chrome.notifications?.onButtonClicked`, `chrome.offscreen`, `chrome.offscreen?.createDocument`, and `chrome.offscreen?.Reason?.LOCAL_STORAGE`.

**Actual** — In the notifications probe, the permission check returned `true` while the extension notifications API was `undefined`. 1Password `8.12.46.29` threw when registering `chrome.notifications.onClicked` and its background content failed to load. Bitwarden `2026.11.0` declares `offscreen`, but WebKit omitted it from `requestedPermissions`. The diagnostic worker running Bitwarden's byte-identical Store script found `chrome.offscreen` undefined, leaving `createDocument` and `Reason.LOCAL_STORAGE` unavailable to its MV3 storage fallback.

**Expected** — Expose the extension APIs and route notification clicks to the worker. If notification delivery or offscreen documents require host participation, please provide supported public hooks. Please report unsupported capabilities through extension permission discovery or document the limitation.

### Filtering

A standalone WebKit reproduction blocked the same Google Ads script even with explicit grants for the fixture and script hosts. A diagnostic copy using `declarativeNetRequestWithHostAccess` and both host grants loaded uBlock's bundled stub. The Store package declares `declarativeNetRequest`, and Sight keeps its existing permission handling. The displayed fixture label **Script loaded** also counted Chrome's extension replacement, so the Network trace is the evidence for the difference.

### Grammarly

The editor control appeared with the original Store package in fresh stock and compatibility profiles, each with the same loopback and `auth.grammarly.com` grants. Typing and clicking produced neither suggestions nor the assistant. The toolbar action also produced no visible popup. On both builds Web Inspector reported an unsupported `chrome-extension://` font URL and a failed `webkit-extension://…/src/css/cheetah.styles.css` request from `RenderWithStyles`. The signed package contains the fonts, and its stylesheets use `chrome-extension://__MSG_@@extension_id__/` in their font URLs. The requested `cheetah.styles.css` is absent from the package.

The same package's worker started in a standalone WebKit probe with the fixture grant alone and with the auth grant added. Safari Web Inspector exposed no live worker target in the Sight run. The package's side-panel code explicitly requires `chrome.sidePanel.open`, which was unavailable in the standalone probe. The cause of the inline suggestions failure remains open.

### DevTools

The developer panel follow-up is tracked in [#36](https://github.com/Shreyasdbz/sight-browser/issues/36).

### Apple iCloud Passwords

On Apple silicon running macOS 27.2.1 (26B131), a standalone probe used Sight’s `ChromeStoreFetcher` and `VerifiedCRX` from `427ff23` to fetch and verify Apple’s Store package. WebKit opened the extracted Manifest V3 resources and reported version **3.4.0**. The signed manifest requests `nativeMessaging`, and its `background.js` contains a `connectNative` call and the Apple host identifier `com.apple.passwordmanager`. [Apple’s Store listing](https://chromewebstore.google.com/detail/icloud-passwords/pejdijmoenmkgeppbflobdenhhabjlaj)

**Pairing is blocked in the current host.** Sight loads Store extensions from a resources directory. Its extension controller implements neither native-message delegate callback. For that loading path the macOS 27.2 WebKit SDK documents no default forwarding to an installed native application. The probe ended at package inspection. Pairing, credential fill, revocation and private exclusion for this extension still need a supported integration and a disposable account. Track those checks in [#39](https://github.com/Shreyasdbz/sight-browser/issues/39). [Apple’s browser extension guide](https://support.apple.com/en-asia/guide/passwords/mchlf7ac261e/mac)

#### Chromium native host discovery

On the same Mac, Apple’s `com.apple.passwordmanager.json` was present in Google Chrome’s system native-host directory. Its allowlist included the signed Store extension’s ID and its executable was under the system Cryptex. The Chromium system directory and the two browsers’ user directories had no corresponding manifest. Chromium 158 selects a different system directory for Google Chrome and unbranded Chromium. It also looks in `NativeMessagingHosts` under the active user-data directory. This is a candidate explanation for the earlier CEF popup failure. [Chromium path selection](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/common/chrome_paths.cc#L459-L490) · [Store popup observation](../research/chromium.md#what-ran)

The [messaging check](../../testing/engine-spike/check-native-messaging.mjs) launched CEF 158.0.6 with two generated extension identities and an empty, disposable data directory on arm64 macOS 27.2.1. The allowed extension received the missing-host error before registration. After registering a fixed echo fixture in the disposable user-data root, it received the synthetic reply. The other extension received the forbidden-origin error. Across all three calls the helper started exactly once. To repeat from the repository root, run:

```sh
node testing/engine-spike/check-native-messaging.mjs "$CEF_APP/Contents/MacOS/cefclient"
```

This qualifies CEF’s host discovery and origin check. Profiles sharing a user-data root share this manifest lookup location. The fixture uses its own identity and never invokes Apple’s helper. The next vendor check is **Passwords → Get Browser Extension** and a synthetic sign-in in an isolated macOS account, first in a browser Apple offers there. Establish a supported handoff for Sight, then repeat pair, cancel, fill, revoke, restart and private exclusion using Apple’s original extension and helper. Capture outcome and versions only. [Apple’s Mac guide](https://support.apple.com/en-asia/guide/passwords/mchlf7ac261e/mac) · [Apple Passwords #39](https://github.com/Shreyasdbz/sight-browser/issues/39)

## Ownership across WebKit windows

Each open regular profile has one WebKit extension controller, catalog of installed packages and set of site grants. Each window supplies separate WebKit tab objects, including for pins whose saved IDs are shared. Install and update reviews belong to the initiating window. A revoke, disable or uninstall cancels a pending update for that extension across the profile. Private and local document pages are excluded from the tab adapter. Switching profiles retires that window’s old handles. The remaining regular windows retain the controller until the last one leaves. [Two-window verification](quality.md#webkit-extension-grants-across-windows)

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

The compatibility follow-up at `cc59db5` passed the unsigned arm64 Xcode suite on macOS 26.6.2 with **32 unit tests and 6 UI tests**, including the new page, popup, worker, and profile-store regression. SightCore build, formatting, and all **37 tests** passed. SightCore line coverage was **99.36%** (776/781), with no changed SightCore executable lines. Formatting for the changed macOS Swift files and `git diff --check` also passed.

The vendor compatibility exit remains open with four broken workflows and one partial workflow. Exact macOS 15.4, signed release builds, authenticated vendor workflows, and a complete keyboard-only and VoiceOver pass of extension management remain unverified. [#33](https://github.com/Shreyasdbz/sight-browser/issues/33)
