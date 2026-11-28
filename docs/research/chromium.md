# Chromium on Apple silicon

## Engine decision

Qualify the Chromium Embedded Framework (CEF) for the optional engine. Keep system WebKit as the default. CEF’s Chrome-style sample ran two developer workflows that failed in Sight’s WebKit host. The stock install flow gave extensions site access immediately. Enabling Chromium’s install-time site-access prompt made on-click access the default before extension code ran. Use that route for the next Sight integration trial. [Feasibility #40](https://github.com/Shreyasdbz/sight-browser/issues/40) · [Native host gate #48](https://github.com/Shreyasdbz/sight-browser/issues/48)

Electron documents per-session loading of unpacked extensions and a subset of Chrome APIs. It would add another application runtime while leaving Store ingestion and several compatibility checks to Sight. Give CEF the first integration trial. [Electron’s extension contract](https://www.electronjs.org/docs/latest/api/extensions)

## What ran

Apple M5 Pro, 48 GiB, arm64 macOS 27.2.1 (26B131). The upstream macOS arm64 client distribution used CEF 158.0.6, revision `23f1736`, with Chromium 158.0.8127.89. The archive was 141,395,766 bytes. Its SHA-1 matched the build index, and its measured SHA-256 was `96342990b86263de4a641e1e711e114e00aceb3b2722043ace5058a0fe7887c0`. Browser checks used fresh, disposable data. [Upstream builds](https://cef-builds.spotifycdn.com/index.html)

| Check | Observed result |
| --- | --- |
| Navigation and recovery | The first-party fixture followed a link and went Back. After deliberate termination of the fixture renderer, the browser reloaded the original tab and retained its regular cookie and local storage. |
| Private storage | Two successive off-the-record Chromium contexts started empty on the same origin. Each could write its own cookie and local storage while the regular tab retained its values. After each disposal, Chromium no longer listed the context or its page target. Sight’s eventual CEF request-context adapter still needs the same test. |
| [React Developer Tools](https://chromewebstore.google.com/detail/fmkadmapgofadopljbjfkapdkoienihi) 8.0.0 | Installed through the Store and native confirmation. The Components panel displayed the fixture’s `SyntheticCounter` and its `SyncExternalStore` count of 2 after two increments. |
| [Redux DevTools](https://chromewebstore.google.com/detail/lmhkpmbekcpmknklioeibfkpmmfibljd) 3.2.12 | Installed through the Store. The action popup showed `@@INIT`, `INCREMENT` and the count changing from 0 to 1. |
| [Apple iCloud Passwords](https://chromewebstore.google.com/detail/icloud-passwords/pejdijmoenmkgeppbflobdenhhabjlaj) 3.4.0 | The Store installed the package. Opening its action on loopback produced Apple’s message that it could not connect to the Mac helper. Pairing and fill remain blocked on this setup. The observation does not identify which side refused the connection. [Apple Passwords #39](https://github.com/Shreyasdbz/sight-browser/issues/39) |
| Site grants | After package approval, all three toolbar actions indicated access on a newly visited loopback site. Redux observed the fixture store before any separate site grant. An unmodified Store flow fails Sight’s default-deny requirement. |

These results cover the upstream Chrome-style browser UI, including a Chromium-created window. The shipping Swift shell, minimum macOS 15.4, extension updates, authenticated password managers and the complete launch matrix remain unqualified. [Sight’s WebKit evidence](../engineering/feature-4-extensions.md#launch-workflow-matrix)

## Native site consent

**Reject the user-preference route for enforcing extension site access.** On the same M5 Pro and macOS build, a disposable Objective-C++ host linked CEF 158.0.6’s public C API at version 15800. Its first-party Manifest V3 extension requested content-script matches for only `http://127.0.0.1/*` and `http://localhost/*`. The script set a marker on the fixture document. The host used fresh regular-profile data, upstream sandboxed helpers and the unpacked synthetic extension.

To repeat this check, use the regular request context’s preference manager before creating the first browser. Write the following dictionary to `extensions.management` with `set_preference`, read it back with `get_preference`, then open a loopback page and navigate to the same fixture under the second hostname.

```json
{"*":{"runtime_blocked_hosts":["*://*"]}}
```

CEF accepted the write and returned the same dictionary. The fixture observed the content-script marker on **both** hostnames. Chromium 158 loads the extension-management dictionary only when its preference comes from a managed source. Setting a user preference in the embedder therefore fails Sight’s default-deny check. This rules out one implementation route. [CEF preference API](https://github.com/chromiumembedded/cef/blob/23f1736/include/cef_preference.h) · [Extension policy lookup](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/extensions/extension_management.cc#L738-L739) · [Chromium’s managed-source check](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/extensions/extension_management.cc#L1005-L1020)

### Withholding access during installation

On November 28, 2026, the upstream arm64 CEF client above ran with `--enable-features=ExtensionInstallSiteAccessOptions` in fresh user-data directories. Its Chrome-style native installation sheet preselected **When You Click the Extension**. Chromium sets `Extension::WITHHOLD_PERMISSIONS` while creating the extension. This avoids a race between the install event and a later permissions edit. The feature is disabled by default in this revision and applies only to eligible extensions requesting host access through an install prompt. [Feature definition](https://github.com/chromium/chromium/blob/158.0.8127.89/extensions/common/extension_features.cc#L107-L110) · [Eligibility](https://github.com/chromium/chromium/blob/158.0.8127.89/extensions/browser/install_prompt_data.cc#L339-L344) · [Dialog default](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/ui/views/extensions/extension_install_dialog_view.cc#L593-L607) · [Installer decision](https://github.com/chromium/chromium/blob/158.0.8127.89/extensions/browser/crx_installer.cc#L939-L947)

| Scenario | What the browser and the page reported |
| --- | --- |
| Install from the Store | Dark Reader 4.9.135 showed the on-click default. Two open loopback sites and fresh visits stayed unstyled. Granting `http://localhost` enabled styling only there. Revocation removed styling on fresh navigation. |
| Extension startup | In two disposable regular profiles, the signed fixture’s install worker tried to mark three already-open fixture pages. All three host permission checks returned false. After three seconds the injection promises were still pending. Neither the install-time marker nor the declarative content-script marker appeared. Fresh navigation and relaunch in the first profile also stayed denied. |
| Positive control | In a third fresh profile, explicitly selecting **Always on All Sites** let the very same install worker mark all three already-open pages. All three permission checks returned true. |
| Explicit grant | Granting `http://localhost` enabled the first profile’s content script there. The numeric loopback address, `sub.localhost`, the second profile and the private tab stayed untouched. The extension later reported exactly `http://localhost/*` for its granted origins. |
| Revoke, crash, replace | After revocation and reload, all three sites were clear. The fixture renderer emitted `Inspector.targetCrashed` and reloaded with access still withheld. Dropping version 2 signed with the same key produced an `onInstalled` event with reason `update`. All three host checks remained false, both markers stayed absent on reload, and granting localhost again displayed the version **2** marker there. |
| Private teardown | With a regular grant active, the extension reported incognito access disabled. The private page remained unmarked. Disposing its off-the-record context and creating another yielded empty cookie and local storage while regular data survived. |

**Integration boundary.** The native sheet also offers **Always on All Sites**. On-click is the default choice for eligible interactive installs. Sight’s per-site-only contract still requires restricting broader choices and other install routes in its own host. Host withholding controls page access. Capabilities such as `tabs` need separate review. The trial used Chromium’s site-access controls, two separate regular browser processes/data roots, and off-the-record contexts created through the inherited DevTools pipe. A Sight-owned request context, private-window controls and verified updater must repeat the matrix before shipping. The three sites used HTTP. The granted pattern was scheme-specific, but HTTPS needs its own negative control. Track the integration and cross-scheme test in [#52](https://github.com/Shreyasdbz/sight-browser/issues/52). [Engine delivery gate](https://github.com/Shreyasdbz/sight-browser/issues/41)

#### Repeat the consent trial

1. Run the following helper. It serves synthetic pages on loopback and signs two CRX3 packages with one temporary key. Leave it running for the test. Quit the disposable clients and stop the helper afterward.

   ```sh
   python3 testing/engine-spike/serve-consent-fixture.py \
     '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
   ```

2. Use the [interactive launcher](../../testing/engine-spike/inspect-consent.mjs) with the verified client, a fresh directory and the first printed URL. It starts CEF with the install feature and an inherited debugging pipe and opens all three fixture tabs before installation.

   ```sh
   profile=$(mktemp -d)
   node testing/engine-spike/inspect-consent.mjs "$CEF_APP/Contents/MacOS/cefclient" "$profile" "$FIRST_FIXTURE_URL"
   ```

   In `chrome://extensions`, enable Developer mode for the synthetic package and drop the printed `v1.crx` onto the page. Verify the selected radio in the native sheet and approve. For the production Store check, install Dark Reader through its listing in a separate fresh client. For the positive control, install the synthetic fixture in a third fresh client, select **Always on All Sites**, and confirm three successful injections on the already-open pages.
3. Open the fixture’s **Extension options**. Expect version 1, reason `install`, three distinct hosts, zero grants and zero successful injections. Check both live markers on every page, then reload. Type `quit` at the launcher and restart with the same arguments. In extension details, change **Site access** to **On specific sites** and add `http://localhost`. Reload all pages. Expect the versioned content marker on localhost alone. Repeat the installation in a second fresh regular data directory and compare the two profiles while the first still has its grant.
4. With the first profile’s grant active and its three tabs reloaded, enter `private` at that launcher. It asserts the regular page’s marker, opens a private page, writes and reads distinct values, disposes the context, and checks both the new private context and the original regular page.
5. Select **On click** again and reload all three fixture tabs. Enter `crash` at the launcher. It waits for an actual crash event, reloads the same fixture renderer’s tab, then checks the markers again. Drop the printed `v2.crx` onto the same Extensions page. Reopen Extension options and require version 2, reason `update` and the same three denied hosts. Reload all pages, then grant localhost again and verify the version 2 marker. A pending injection is observed only up to the report deadline. Check the live page markers as well.

## One-page cost

| Build | Launch median (range), ms | Idle aggregate RSS, MiB | Processes counted | App on disk, MiB |
| --- | ---: | ---: | ---: | ---: |
| Sight WebKit Debug, `427ff23` | 508 (490–2988) | 127.4 | 4 | 9.4 |
| CEF sample Release | 502 (365–1960) | 783.2 | 8 | 350.8 |

The benchmark alternates five launches per engine with a new workspace or CEF profile directory, using the same loopback page. Time runs from spawning the app to a server beacon after two animation frames. RSS sums the app and its helpers after 30 seconds on the first run. CEF uses its process tree. For WebKit, the script counts newly appearing WebContent, Networking and GPU processes. Run on an otherwise idle machine to limit attribution error. RSS can count shared pages more than once. App size is allocated disk space from `du -sk`. System WebKit resides outside Sight’s app bundle. The comparison uses an upstream release client and a Sight Debug shell with a disposable bundle ID. Treat these as exploratory measurements. The dedicated-Mac performance budget uses physical footprint across more workloads. [Profiling protocol](../engineering/feature-1-session.md)

## Repeat the checks

Download the matching macOS arm64 **client** archive from the upstream builds and verify its digest before extraction. From the repository root, set `CEF_APP` to the extracted `cefclient.app`. The disposable macOS launchers select `--use-mock-keychain` before startup. Chromium uses an in-memory test keychain for Safe Storage. A fresh user-data directory alone still uses the login keychain. Use only synthetic browser data in these runs. [Chromium key provider](https://github.com/chromium/chromium/blob/158.0.8127.89/components/os_crypt/async/browser/keychain_key_provider.mm#L43-L58)

The Node 22+ check starts its own loopback fixture and controls only the spawned client over inherited pipes.

```sh
node testing/engine-spike/check-cef.mjs "$CEF_APP/Contents/MacOS/cefclient"

study=$(mktemp -d)
xcodebuild -project apps/macos/Sight.xcodeproj -scheme Sight -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$study/build" \
  PRODUCT_BUNDLE_IDENTIFIER=org.sightbrowser.EngineStudy CODE_SIGN_IDENTITY=- build
python3 testing/engine-spike/compare-launch.py \
  "$study/build/Build/Products/Debug/Sight.app" "$CEF_APP"
```

For the interactive comparison, copy [counter.html](../../testing/engine-spike/counter.html) to a temporary fixture directory. Put React and React DOM 18.3.1’s `umd/react.development.js` and `umd/react-dom.development.js` and Redux 4.2.1’s `dist/redux.js` alongside it. Serve the directory using `python3 -m http.server --bind 127.0.0.1`. Launch cefclient with `--use-mock-keychain`, `--cache-path` and `--user-data-dir` pointing to a disposable directory, then install the listed versions through the Store. Load `/counter.html`, increment the counter, open the Redux action, and use F12 to inspect React’s Components panel. Use a disposable macOS account with synthetic credentials for any pairing or fill test.

## Distribution ownership

Sight’s desktop release maintainer owns the bundled Chromium channel. Monitor upstream stable and security releases daily, triage security releases on publication, and record the CEF revision, Chromium version and archive digest for each release candidate. Exercise the site-grant, private-context and renderer-recovery checks before promoting a patch. If a safe build is unavailable, pause distribution of the optional engine and preserve users’ local workspaces.

Keep the framework and helper applications in the desktop distribution. Initialize the macOS sandbox for helper processes, sign nested code with the required entitlements, and verify a notarized build on a clean Mac. Include CEF’s license and Chromium’s bundled third-party notices. Stage updates atomically. Rehearse rollback with compatible profiles or use a forward repair when an engine data migration prevents downgrade. Account-free workspace export and recovery remain available. A signed update drill is still open. [CEF embedding guide](https://github.com/chromiumembedded/cef/blob/23f1736/docs/general_usage.md) · [CEF license](https://github.com/chromiumembedded/cef/blob/23f1736/LICENSE.txt) · [Sight release gates](../engineering/release.md#desktop)
