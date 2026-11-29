# Chromium on Apple silicon

## Engine decision

Qualify the Chromium Embedded Framework (CEF) for the optional engine. Keep system WebKit as the default. CEF’s Chrome-style sample ran two developer workflows that failed in Sight’s WebKit host. The stock install flow gave extensions site access immediately. Enabling Chromium’s install-time site-access prompt made on-click access the default before extension code ran. The Sight-owned trial below found that a mandatory policy can cap a broad grant, but production macOS CEF lacks a qualified way to receive that policy from Sight. [Feasibility #40](https://github.com/Shreyasdbz/sight-browser/issues/40) · [Native host gate #48](https://github.com/Shreyasdbz/sight-browser/issues/48)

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

## Sight-owned grant enforcement

Sight’s [standalone macOS host](../../testing/engine-spike/macos-grant-host/main.mm) ran against CEF 158.0.6 on the M5 Pro above. It creates the regular profile and an in-memory private request context through CEF’s public C API. The executable, bundle ID and user-data root belong to the experiment. Its default startup switch disables user extensions. The fixture-only opt-in uses Chromium’s **local policy testing provider** to supply mandatory `ExtensionSettings` before the signed extension starts. This provider is a diagnostic facility. [CEF request context](https://github.com/chromiumembedded/cef/blob/23f1736/include/cef_request_context.h) · [Chromium test policy lifecycle](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/policy/chrome_browser_policy_connector.cc#L195-L223)

The test blocks all hosts and permits only `http://localhost` for the signed fixture ID. Repeat the blocked-host list on every per-ID entry because Chromium does not inherit it from the wildcard entry. The fixture requests both HTTP and HTTPS and uses both programmatic and declarative scripts. The browser’s extension-management UI remains reachable. [Chromium extension policy schema](https://github.com/chromium/chromium/blob/158.0.8127.89/components/policy/resources/templates/policy_definitions/Extensions/ExtensionSettings.yaml) · [Host restriction evaluation](https://github.com/chromium/chromium/blob/158.0.8127.89/extensions/common/permissions/permissions_data.cc#L644-L660)

| Native path | Outcome on macOS 27.2.1 |
| --- | --- |
| Install with **Always on All Sites** | The startup worker received three injection rejections and marked the already-open HTTP localhost page. HTTPS localhost, numeric loopback and the subdomain stayed unmarked. All four `permissions.contains` calls returned true, so the worker’s actual result and the DOM markers are essential. |
| Same-key signed replacement | Version 2 reported reason `update` and the same one success and three rejections. Reloading the four pages produced the version 2 content marker on HTTP localhost alone. |
| Chromium settings | Selecting **On click** narrowed access. Switching back to **On all sites** restored only the one HTTP site permitted by policy. |
| Revocation, relaunch, second profile | Relaunching the installed profile with an empty site list denied the previously allowed page. A second regular user-data root denied all four sites even after explicit broad approval. A renderer crash and reload preserved the denial. |
| Private lifecycle | A newly created private context started unmarked. After writing and reading distinct cookie and local storage values, closing that private browser and creating another CEF in-memory request context yielded empty private storage. The regular values survived. |
| Private settings | Selecting **Allow in Incognito** made the extension report private access enabled. Reloading the regular profile’s allowed HTTP site in its private context then produced the version 2 marker. An in-memory request context alone cannot enforce Sight’s private extension exclusion. |
| Extension-disabled startup | Relaunching an installed profile with extensions disabled left every page unmarked, including the private page, and the extension’s report became inaccessible. The fixture worker was absent. Dropping the signed package onto the reachable Extensions settings page showed **Installation is not enabled**, and the runtime remained unavailable. The same result held on a profile previously granted incognito access. |

**Release decision.** Keep third-party extensions disabled in a candidate stock CEF host. Keep WebKit as the extension-capable shipping path. Defer a downstream Chromium fork. Changing the install dialog leaves updates, restored extensions, management and private opt-in with independent authority. The existing Chromium policy evaluation is a better integration point. A suitable upstream CEF API would accept an embedder-owned per-profile policy before loading any extension, update it when Sight commits grants, and enforce a separate extension-disabled private context. It must compose with administrator policy. Qualification must include all installation routes, revocation under concurrent navigation, other APIs used by each supported extension, signed macOS builds and a security-update/rollback drill.

The available macOS platform policy source uses OS-managed preferences. A process-local `--policy` switch provider is compiled for Android debug builds. The local testing provider consumes its startup setting and can be reverted through Chromium’s policy UI. None supplies a supported, durable grant ledger for consumer macOS profiles. A private fork would require rebuilding and signing the engine and helpers on every security roll, retesting the policy hooks and private lifecycle, and rehearsing rollback across profile migrations. Sight has qualified upstream binaries only. Revisit a downstream patch when an owned build and update lane can sustain it or an upstream hook lands. [CEF platform policy setting](https://github.com/chromiumembedded/cef/blob/23f1736/include/internal/cef_types.h#L478-L490) · [Command-line provider](https://github.com/chromium/chromium/blob/158.0.8127.89/components/policy/core/common/command_line_policy_provider.cc#L20-L37) · [Test policy controls](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/ui/webui/policy/policy_ui_handler.cc#L382-L400) · [Open production gate #52](https://github.com/Shreyasdbz/sight-browser/issues/52)

### Repeat the native policy matrix

Use the matching arm64 CEF **minimal** SDK headers and the **client** app from the upstream build index. The minimal archive’s indexed SHA-1 was `63faae7ccd6a497430c06d26b17c4cac20dca387`. Verify the client’s SHA-256 recorded above. The test creates an ad hoc research app, temporary signing key, and loopback certificate. The TLS exception is pinned to that certificate’s public key. All browser and packer processes use the mock keychain. Set `CEF_SDK` and `CEF_APP` to the extracted SDK directory and client app respectively, then run:

```sh
study=$(mktemp -d)
testing/engine-spike/macos-grant-host/build.sh "$CEF_SDK" "$CEF_APP" "$study/SightGrantStudy.app"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
  -addext subjectAltName=DNS:localhost -keyout "$study/test.key" -out "$study/test.crt"
python3 testing/engine-spike/serve-consent-fixture.py \
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' \
  --tls-cert "$study/test.crt" --tls-key "$study/test.key"
```

Leave the server running. In another terminal set `HOST` to the built `SightGrantStudy.app/Contents/MacOS/SightGrantStudy` and `METADATA` to the printed `study.json`. The profiles live under the fixture’s temporary directory. The driver accepts the following modes.

1. Run `node testing/engine-spike/macos-grant-host/check.mjs "$HOST" "$METADATA" A allow-http`. Enter `prepare-install`, drop the printed `v1.crx` onto Extensions, explicitly select **Always on All Sites**, and approve the synthetic package. Enter `install` and `private-reset`. Enter `prepare-install` again, drop `v2.crx` and enter `update`. These commands assert the startup-worker results and reload the pages.
2. Enter `settings`, set **Site access** to **On click**, reload and inspect the pages. Return to **On all sites** and enter `pages-v2`. In the same details UI, switch on **Allow in Incognito**. Enter `private-setting-v2` to confirm the known private-mode limitation, then `quit`.
3. Relaunch the same command with `A off` and enter `disabled`. Enter `prepare-install`, drop the signed package again and dismiss the installation-disabled message. Enter `disabled`, `private-reset`, `quit`. Relaunch with `A deny` and enter `pages-v2`, `crash`, `quit`. The driver waits for the renderer’s crash event and checks the reloaded pages. In a second profile use `B deny`, repeat the v1 installation with the broad choice and enter `install`. An empty site list must deny all four attempts. Quit before stopping the fixture server.

## Chromium inside a Sight tab

The optional development build compiles the same SwiftUI window, tab store and navigation controls as Sight. A tab owns one native child view. The AppKit stage moves that view between layout containers, as Search does with its WebKit pages in [Stage.swift](https://github.com/driceroland/Search/blob/10ed7b29db4b90f60fd9abf31355b073d2d5bec4/Sources/Search/Stage.swift). Each Chromium tab has its own browser and history. Regular tabs in a Sight profile share a CEF request context. Private tabs share a memory-only context until the last private tab closes.

On Apple silicon macOS 27.2.1, the regular and private browsers both returned **Alloy** from `GetRuntimeStyle()` when created with Sight’s parent NSView. Earlier Store and developer tools results used a Chrome-style top-level window. Those extension workflows still require qualification in the chosen product host. [CEF’s macOS contract](https://github.com/chromiumembedded/cef/blob/23f1736/include/internal/cef_types_mac.h#L145-L155) · [Native integration issue](https://github.com/Shreyasdbz/sight-browser/issues/95)

Closing an embedded Alloy browser with the default close handler asked AppKit to close the entire Sight window. The adapter now handles CEF’s close by detaching only its child view. The application waits for the last browser to close before shutting down CEF. The AppKit event pump also needs a bounded idle timer to service Chromium IPC between scheduling callbacks. [CEF close handling](https://github.com/chromiumembedded/cef/blob/23f1736/libcef/browser/native/browser_platform_delegate_native_mac.mm#L339-L346) · [Upstream event pump](https://github.com/chromiumembedded/cef/blob/23f1736/tests/shared/browser/main_message_loop_external_pump.cc)

The embedded host maps CEF’s foreground and background tab dispositions for user-initiated links to Sight tabs. Sight verifies the originating tab and page instance, inherits its privacy mode and keeps the study’s loopback URL restriction. The independent popup handler continues to reject new CEF windows. [CEF request handler](https://github.com/chromiumembedded/cef/blob/23f1736/include/cef_request_handler.h)

### Repeat the embedded tab check

Use Xcode, CMake and the pinned arm64 minimal SDK and client described above. Run on the physical Mac with synthetic fixture data. The native input check needs Accessibility access for its driver and a visible test window. The build directory must be new.

```sh
study="$(mktemp -d)"
testing/engine-spike/embedded-tab/build.sh "$CEF_SDK" "$CEF_APP" "$study/build"
python3 testing/engine-spike/embedded-tab/check.py "$study/build/ChromiumStudy.app"
```

The harness starts a server on a random loopback port and launches the extension-disabled study with a fresh workspace and Chromium profile. The development adapter accepts the selected fixture origin for page navigation and CEF resource requests. A second local server observes a blocked image and typed address. The study uses Chromium’s mock Safe Storage keychain. Normal Quit removes the temporary workspace. A forced process exit can leave synthetic data in the system temporary directory.

The ordinary Sight build has no CEF SDK or CMake dependency. The resulting study bundle uses local ad hoc signing, includes the upstream notices, and registers no file or URL handlers. Durable encrypted profiles have a [separate Keychain identity gate](https://github.com/Shreyasdbz/sight-browser/issues/97). The production engine selector, general web permissions, downloads, spoken VoiceOver, signing and update drills remain under [engine choice #41](https://github.com/Shreyasdbz/sight-browser/issues/41). WebKit remains the release engine.

### Saving attachments in embedded Chromium

The selected tab hands the original CEF download to Sight’s Downloads surface. After the user chooses a new file, CEF continues that request into temporary storage. Cancel discards the transfer. The same destination sheet and status list serve both engines. Open the list from the toolbar or with **Option+Cmd+L**. The native test activated links by pointer and keyboard. Chromium can require another user gesture for successive downloads. [Download acceptance criteria](https://github.com/Shreyasdbz/sight-browser/issues/101) · [CEF download callbacks](https://github.com/chromiumembedded/cef/blob/23f1736/include/cef_download_handler.h)

Chromium can allocate an intermediate file before the destination callback. The host sets and reads back the download directory on the global, regular and private request contexts before navigation. Each process holds an exclusive lock on its own temporary directory. Normal Quit drains transfers and removes the directory. The next valid launch reclaims a crashed process’s Chromium scratch directory while preserving directories locked by live instances. A force quit during the final copy can also leave a temporary file in macOS’s item replacement directory on the chosen volume.

After Chromium finishes, Sight copies file contents in bounded chunks on a worker, marks the staged copy as a web download and publishes it on the chosen volume with `RENAME_EXCL`. An existing file or symlink keeps its place even if it appeared during the transfer. The user’s file contains no copied browser-origin attributes. A private session discards its transfer list and cancels incomplete downloads when its last tab closes. Explicitly saved files belong to the user. [Search’s native transfer handoff](https://github.com/driceroland/Search/blob/10ed7b29db4b90f60fd9abf31355b073d2d5bec4/Sources/Search/Browser.swift#L9050) · [Chromium’s intermediate file](https://github.com/chromium/chromium/blob/158.0.8127.89/components/download/internal/common/base_file.cc#L131-L165)

Sight’s visible Downloads list lasts for the session. In a retained study profile Chromium also kept regular download rows in its History database after Quit. The same profile contained none of the private fixture’s unique address, filename or cookie markers. Regular engine-history retention remains a release dependency for durable Chromium browsing. [Retention gate #102](https://github.com/Shreyasdbz/sight-browser/issues/102)

Run the download check on the physical Mac with the development study, a visible window and an Accessibility-authorized driver. The harness chooses destinations in its own temporary directory.

```sh
python3 testing/engine-spike/embedded-tab/check-downloads.py "$study/build/ChromiumStudy.app"
python3 testing/engine-spike/embedded-tab/check-download-scratch.py
```

### Regular download history after restart

**Decision.** Keep regular downloads in durable Chromium profiles behind [#102](https://github.com/Shreyasdbz/sight-browser/issues/102). The embedded host uses Alloy. Chromium's exit policy runs when the last Chrome browser window for a profile closes. The pinned CEF API exposes destination selection and cancellation. Making an original attachment transient would require an earlier engine hook. A downstream fork for the exit policy alone would still leave recovery and Safe Browsing metadata to qualify. The next engine candidate needs either a supported way to make an original transfer transient or profile-scoped removal with a completion callback and crash recovery. [CEF download interface](https://github.com/chromiumembedded/cef/blob/23f1736/include/cef_download_handler.h) · [Chromium window lifecycle](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/profiles/profile_manager.cc#L2292-L2343) · [Chromium history eligibility](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/download/download_history.cc#L890-L908)

On arm64 macOS 27.2.1 we compared the merged download build with a disposable build that used CEF’s `SetPreference` to set `browser.clear_data.clear_on_exit` to the single-element list `["download_history"]`. The candidate required an equal `GetPreference` result alongside download-directory setup. The regular profile retained the setting after restart. Both builds kept seven regular download rows through normal Quit and relaunch. Cancelling the picker still produced a row. When Chromium completed the transfer before Sight encountered a missing destination, Chromium recorded a completed download. The release check also follows an authenticated redirect and counts each hop separately. [Exit policy and crash semantics](https://github.com/chromium/chromium/blob/158.0.8127.89/components/policy/resources/templates/policy_definitions/Miscellaneous/ClearBrowsingDataOnExitList.yaml)

In a second trial the fixture saved one attachment and killed its own app during the next transfer. The immediate SQLite snapshot had zero download rows. The current LevelDB values for both GUIDs contained their original URLs. Safe Browsing’s `DownloadMetadata` held the completed attachment URL. After recovery and normal Quit, SQLite held a completed row and a cancelled row. The outcome repeated with the candidate installed as a replacement and with the candidate on both launches. The saved bytes, regular HttpOnly cookie, unrelated navigation and rendered zoom survived. The partial destination stayed absent, and the next launch reclaimed the dead process’s scratch directory. Chromium’s own download-removal notification participates in Safe Browsing cleanup. [Safe Browsing metadata owner](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/safe_browsing/incident_reporting/download_metadata_manager.cc#L475-L487)

We then opened the native Downloads page in a disposable Chrome-style CEF window using the same pinned engine and regular request context. Each run started with an independent copy of the two-transfer fixture. We removed the exit preference from the three Clear All comparison copies. The window showed both entries, and pressing Clear All emptied the visible list. After a clean close we measured the following on disk.

| Starting point and action | SQLite download rows | Live shared LevelDB records with a transfer URL | Attachment URLs in Safe Browsing metadata |
| --- | ---: | ---: | ---: |
| Recovered profile before opening the window | 2 | 2 | 1 |
| Recovered profile, close without clearing | 2 | 0 | 1 |
| Recovered profile, press Clear All and close | 0 | 0 | 1 |
| Immediate crash snapshot, press Clear All after recovery and close | 0 | 0 | 1 |
| Recovered profile, close with the exit preference enabled | 0 | 0 | 1 |

The unrelated visit, stored cookie and per-host zoom setting survived each run. Clear All removed the SQLite entries. Opening and closing the control window was already sufficient to clear the matching live LevelDB entries. Every run retained the completed attachment URL in `DownloadMetadata`.

Marking a download transient would skip ordinary History insertion. The crash-recovery writer has a separate persistence decision, and Chromium’s time-range removal skips active transfers. We will keep this feature gated and qualify all three stores on engine upgrades. These results do not justify maintaining a Chromium fork for the transient flag alone. [History writer](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/download/download_history.cc#L889-L909) · [Recovery writer](https://github.com/chromium/chromium/blob/158.0.8127.89/components/download/internal/common/in_progress_download_manager.cc#L563-L589) · [Removal of finished transfers](https://github.com/chromium/chromium/blob/158.0.8127.89/content/browser/download/download_manager_impl.cc#L1244-L1278)

Use a disposable study and a QA Python environment with Snappy-enabled LevelDB and `plyvel==1.5.1` installed. The strict command currently exits with a retention failure. For upgrade qualification, pass the old study as the first argument and the candidate with `--relaunch-with`. Add `--force-exit` to interrupt an active transfer and check the recovered profile. Without the strict option the command reports engine records and still requires the visible list, saved files, cookie, unrelated navigation and private-marker checks to pass.

```sh
python3 testing/engine-spike/embedded-tab/check-download-retention.py
python3 testing/engine-spike/embedded-tab/check-downloads.py "$study/build/ChromiumStudy.app" --require-session-only
```

The check opens temporary copies of the shared LevelDB stores. It reads current keys and values with checksum verification, reports regular transfer URL matches, and fails on private markers. It also scans raw profile bytes for private markers. For regular transfers it reports obsolete file bytes separately from live records. Strict qualification requires a readable store whenever one exists.

### Searching Chromium tab content with Cmd+K

After an eligible regular page settles, the embedded host runs the [shared bounded text reader](../../apps/macos/Sight/CommandPalette.swift) in a Chromium isolated world. CEF’s in-process DevTools interface identifies the main frame and its unique execution context. The reader has two seconds to return. Navigation, renderer loss and tab close invalidate the request. The palette searches a local snapshot as the user types. An unavailable excerpt leaves the tab searchable by its title and URL.

Rebuild the [development host](../../testing/engine-spike/embedded-tab/build.sh), then run the native fixture on a Mac with the study driver’s Accessibility access.

```sh
python3 testing/engine-spike/embedded-tab/check-palette.py "$study/build/ChromiumStudy.app"
```

### Find in the displayed Chromium tab

The experimental host sends Find and StopFinding directly to the displayed CEF browser. Cmd+F opens Sight’s Find bar. Typing searches after a short pause. Return or Cmd+G advances, including when pressed during that initial pause. Cmd+Shift+G goes back. Navigation, closing the bar and renderer loss retire the active search. The query stays out of page scripts and the macOS Find pasteboard.

On physical arm64 macOS 27.2.1, searching for three separated headings returned ordinals **1 → 2 → 3 → 1 → 3**. The viewport stayed at the first heading throughout. This leaves [#105](https://github.com/Shreyasdbz/sight-browser/issues/105) open. The pinned CEF wrapper passes false to Chromium’s scroll-to-match parameter. Requalify against an upstream fix before enabling this workflow for release. A page-script workaround would have to handle nested scroll containers, frames and hidden content. [CEF issue 4372](https://github.com/chromiumembedded/cef/issues/4372) · [Pinned CEF implementation](https://github.com/chromiumembedded/cef/blob/23f1736/libcef/browser/browser_host_base.cc#L639-L658)

Run the strict check on the study app with the Mac desktop available. It verifies ordinals, no-match and clear, same-address reload, split-pane targeting, tab closure, renderer recovery, private storage and the native pasteboard before asserting viewport movement.

```sh
python3 testing/engine-spike/embedded-tab/check-find.py "$study/build/ChromiumStudy.app"
```

### Page zoom and private profiles

Zoom In, Zoom Out and Actual Size use CEF’s native page zoom in the embedded study. Chromium sets the zoom for the site in its own request context. The regular default workspace uses the `Sight Default` directory. Named regular profiles keep their UUID directories. Chromium’s internal `Default` profile stays free of Sight browsing data because CEF creates off-the-record contexts from it. At initialization, Chromium copies the parent’s site zoom levels and subscribes to later changes. [CEF context creation](https://github.com/chromiumembedded/cef/blob/23f1736/libcef/browser/chrome/chrome_browser_context.cc#L149-L166) · [Chromium zoom inheritance](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.89/chrome/browser/profiles/off_the_record_profile_impl.cc#326)

Search also remembers a regular site’s zoom and skips writing private changes. Its WebKit adapter stores those preferences itself. Sight uses Chromium’s own site preferences in the Chromium study. [Search page zoom](https://github.com/driceroland/Search/blob/10ed7b29db4b90f60fd9abf31355b073d2d5bec4/Sources/Search/Tab.swift#L555-L579)

### Safe Storage identity and restart qualification

Sight configures both OSCrypt fields before initializing CEF. Keep the service and account names stable across releases. They select the Keychain item that protects the cookie encryption key. A different cache directory alone does not give a browser its own Keychain identity. [Pinned CEF settings](https://github.com/chromiumembedded/cef/blob/23f1736/include/internal/cef_types.h#L516-L532) · [CEF startup](https://github.com/chromiumembedded/cef/blob/23f1736/libcef/common/chrome/chrome_main_delegate_cef.cc#L335-L347)

| Build | Service and account | Storage |
| --- | --- | --- |
| Chromium development study | `Sight Development Safe Storage` / `Sight Development` | Chromium’s mock keychain. The default tab check removes its temporary directory on Quit. The storage harness owns one temporary profile across successive launches. |
| Developer ID qualification | `Sight Safe Storage` / `Sight` | The system Keychain in a dedicated macOS test account or clean host. The executable requires the shipping identifier, the Developer ID Application certificate for the team pinned at assembly, a fixture port and an explicit qualification run. |
| Ordinary Sight | System WebKit | This build does not initialize CEF. |

Run the development restart check after building the study. It sets a synthetic persistent HttpOnly cookie at the loopback server and writes a separate DOM storage marker. After Quit, it checks the cookie database for an encrypted regular row and the workspace for private markers. Relaunch must send the original cookie back to the server and recover the regular DOM storage. Supply two differently sealed builds to run the replacement and rollback checks at a single installation path.

```sh
python3 testing/engine-spike/embedded-tab/check-storage.py "$study/build/ChromiumStudy.app"
# With a second reviewed build:
python3 testing/engine-spike/embedded-tab/check-storage.py "$study/build/ChromiumStudy.app" \
  --replacement "$replacement/build/ChromiumStudy.app"
```

Chromium’s fake provider supplies the same synthetic password across processes. The mock run exercises cookie encryption, persistence and private teardown. The real-store gate requires an independently observed item and actual access by both signed binaries. Follow the [signing and isolated-host procedure](../../testing/engine-spike/embedded-tab/storage-signing.md). Record whether macOS displayed an access prompt at first launch, relaunch, replacement and rollback. An attributes-only lookup cannot establish the prompt result. [Chromium mock keychain](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.89/crypto/apple/fake_keychain_v2.mm#379) · [Apple on Keychain access and code identity](https://developer.apple.com/library/archive/technotes/tn2206/_index.html#//apple_ref/doc/uid/DTS40007919-CH1-TNTAG211)

**Failure and rollback.** A candidate whose team or identifier fails the qualification requirement exits before loading CEF. Before opening a reusable profile, Sight checks its stored provider, service and account against the running build. The system provider also identifies the signing team. The version of the marker identifies the profile layout. Version 2 reserves Chromium’s `Default` directory as the private parent. Version 1 study builds used that directory for regular browsing. Each version refuses to open a run prepared by the other. Reopen an old synthetic run with its matching binary or start a fresh run for the new layout. Sight refuses a mismatch or a nonempty directory with no identity marker. This check cannot detect deletion or replacement of the Keychain item itself. Preserve the protected item and an offline profile backup when testing an update. An unavailable encryption key can prevent new cookie writes. If decryption fails on load, this Chromium version can delete rows for the affected domain. Test a suspected wrong key, incompatible build or migration only against a disposable copy. For rollback, close Sight and use the previous signed application with the same service, account and compatible profile format. Do not rename or delete a shared Chrome or Chromium item. [Pinned cookie load failure](https://github.com/chromium/chromium/blob/158.0.8127.89/net/extras/sqlite/sqlite_persistent_cookie_store.cc#L930-L964) · [Cookie write failure](https://github.com/chromium/chromium/blob/158.0.8127.89/net/extras/sqlite/sqlite_persistent_cookie_store.cc#L1360-L1372)

## One-page cost

| Build | Launch median (range), ms | Idle aggregate RSS, MiB | Processes counted | App on disk, MiB |
| --- | ---: | ---: | ---: | ---: |
| Sight WebKit Debug, `427ff23` | 508 (490–2988) | 127.4 | 4 | 9.4 |
| CEF sample Release | 502 (365–1960) | 783.2 | 8 | 350.8 |

The benchmark alternates five launches per engine with a new workspace or CEF profile directory, using the same loopback page. Time runs from spawning the app to a server beacon after two animation frames. RSS sums the app and its helpers after 30 seconds on the first run. CEF uses its process tree. For WebKit, the script counts newly appearing WebContent, Networking and GPU processes. Run on an otherwise idle machine to limit attribution error. RSS can count shared pages more than once. App size is allocated disk space from `du -sk`. System WebKit resides outside Sight’s app bundle. The comparison uses an upstream release client and a Sight Debug shell with a disposable bundle ID. Treat these as exploratory measurements. The dedicated-Mac performance budget uses physical footprint across more workloads. [Profiling protocol](../engineering/feature-1-session.md)

## Tab audibility and output mute

On arm64 macOS 27.2.1, system WebKit reported a playing state for a looping silent PCM file with the element muted and unmuted. Suspending all media stopped its playhead. Search reads WebKit’s private audio observer and mute flags. Sight keeps those interfaces outside its shipping WebKit shell. [Search at the reviewed revision](https://github.com/driceroland/Search/blob/10ed7b29db4b90f60fd9abf31355b073d2d5bec4/Sources/Search/Tab.swift#L2167) · [WebKit playback state](https://developer.apple.com/documentation/webkit/wkwebview/requestmediaplaybackstate(completionhandler:))

In the Sight-owned CEF 158.0.6 host, two regular browser instances played synthetic eight-second PCM files. With extensions disabled, calling the public browser host mute setter on the subject changed the two output mute flags from 0/0 to 1/0 and back to 0/0. During the muted sample, both playheads advanced by more than 0.35 seconds. This test measured engine state and playback continuity. [CEF audio mute](https://github.com/chromiumembedded/cef/blob/23f1736/include/cef_browser.h#L1027)

For an independent audibility check, a disposable profile loaded a fixture extension with no permissions, host matches or content scripts. Its report page used the public tabs API. Each browser instance ran an oscillator connected to a gain node. Both contexts were running, and zero gain reported two quiet tabs. Raising only the subject gain marked the subject audible. Raising the control gain marked both. Returning each gain to zero cleared the corresponding flag. Starting and removing an oscillator inside a same-origin iframe marked and cleared the parent tab. The report received six matching audible transitions across the two tab IDs. With the host’s extension-disabled setting restored, both browser instances opened and the fixture worker was absent in 20 consecutive inventories. [Chrome tabs API](https://developer.chrome.com/docs/extensions/reference/api/tabs#event-onUpdated)

The extension-disabled Chromium study exposes output mute in each live tab’s actions. Ordinary tab rows also have a speaker button reachable with Tab and Space. A muted pin exposes an Unmute button beside its tile. The accessible action names the tab, and the value reports the browser host’s mute flag. The control acts on the tab that owns it and keeps mute state out of the workspace folder. [Native sidebar qualification](../engineering/quality.md#chromium-sidebar-output-mute)

The extension-based audibility observer remains a fixture. Orbit estimates audibility from a frame’s playing media elements, mute flags and volume. A silent track can satisfy those conditions, and an oscillator can produce sound without a media element. Sight’s automatic indicator still needs a signal in the extension-disabled host with reliable tab attribution. [Orbit media observer](https://github.com/emilnator/orbit/blob/8dec3ea3f90287b77f262d2fe5a9bbd2c6bb7658/app/src/page_scripts/audio.js#L26-L39) · [Tab audio #59](https://github.com/Shreyasdbz/sight-browser/issues/59) · [Engine delivery #41](https://github.com/Shreyasdbz/sight-browser/issues/41)

### Passive audibility in extension-disabled Alloy

A real Alloy browser and a regular and private DevTools-created page loaded the same fixture URL in the standalone study. Chromium’s performance graph distinguished all three, and the native Alloy main-frame identifier matched exactly one graph page. Playing silent PCM and a running zero-gain oscillator kept the page quiet. A PCM tone, a nonzero-gain oscillator and a cross-site child oscillator each marked the owning page audible. The engine continued reporting the tone while the native host reported output muted. Renderer loss cleared the private page’s signal, recovery produced a new transition and closing the tab removed its node. [CEF frame identity](https://github.com/chromiumembedded/cef/blob/23f1736/libcef/common/frame_util.cc#L56-L65) · [Physical Mac fixture](../../testing/engine-spike/check-tab-audibility.mjs)

The regular diagnostic reader also received the private page’s URL, context identity and sound state. Its graph subscription starts by enumerating every page, frame, process and worker. The fixture filters synthetic pages inside the reader and polls their descriptions for changes. Filtering after delivery still puts private page metadata into a regular renderer. **Keep the graph reader out of Sight.** [Subscription scope](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/ui/webui/discards/graph_dump_impl.cc#L157-L184) · [Page metadata](https://github.com/chromium/chromium/blob/158.0.8127.89/components/performance_manager/graph/page_node_impl_describer.cc#L60-L80)

Use an upstream browser-scoped notification when a supported CEF release exposes it. The open proposal forwards Chromium’s detected audibility to the display handler on the UI thread with the browser identity and one Boolean. Its patch at `35ce4e6` applied cleanly to the pinned CEF source during qualification. The released 158.0.6 headers lack the callback, and the proposal uses CEF’s experimental API guard. Defer a downstream runtime build for the indicator so engine security fixes can continue to use upstream arm64 artifacts. Requalify an available release with the same audio, mute, private and renderer cases and the real sidebar. [CEF proposal](https://github.com/chromiumembedded/cef/pull/4335) · [Sight indicator gate](https://github.com/Shreyasdbz/sight-browser/issues/167)

## Repeat the checks

Download the matching macOS arm64 **client** archive from the upstream builds and verify its digest before extraction. From the repository root, set `CEF_APP` to the extracted `cefclient.app`. The disposable macOS launchers select `--use-mock-keychain` before startup. Chromium uses an in-memory test keychain for Safe Storage. A fresh user-data directory alone still uses the login keychain. Use only synthetic browser data in these runs. [Chromium key provider](https://github.com/chromium/chromium/blob/158.0.8127.89/components/os_crypt/async/browser/keychain_key_provider.mm#L43-L58)

The Node 22+ check starts its own loopback fixture and controls only the spawned client over inherited pipes.

```sh
node testing/engine-spike/check-cef.mjs "$CEF_APP/Contents/MacOS/cefclient"

study=$(mktemp -d)
tools/xcodebuild-sight -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$study/build" \
  PRODUCT_BUNDLE_IDENTIFIER=org.sightbrowser.EngineStudy CODE_SIGN_IDENTITY=- build
python3 testing/engine-spike/compare-launch.py \
  "$study/build/Build/Products/Debug/Sight.app" "$CEF_APP"
```

For the interactive comparison, copy [counter.html](../../testing/engine-spike/counter.html) to a temporary fixture directory. Put React and React DOM 18.3.1’s `umd/react.development.js` and `umd/react-dom.development.js` and Redux 4.2.1’s `dist/redux.js` alongside it. Serve the directory using `python3 -m http.server --bind 127.0.0.1`. Launch cefclient with `--use-mock-keychain`, `--cache-path` and `--user-data-dir` pointing to a disposable directory, then install the listed versions through the Store. Load `/counter.html`, increment the counter, open the Redux action, and use F12 to inspect React’s Components panel. Use a disposable macOS account with synthetic credentials for any pairing or fill test.

## Distribution ownership

Sight’s desktop release maintainer owns the bundled Chromium channel. Monitor upstream stable and security releases daily, triage security releases on publication, and record the CEF revision, Chromium version and archive digest for each release candidate. Exercise the site-grant, private-context and renderer-recovery checks before promoting a patch. If a safe build is unavailable, pause distribution of the optional engine and preserve users’ local workspaces.

Keep the framework and helper applications in the desktop distribution. Initialize the macOS sandbox for helper processes, sign nested code with the required entitlements, and verify a notarized build on a clean Mac. Include CEF’s license and Chromium’s bundled third-party notices. Stage updates atomically. Rehearse rollback with compatible profiles or use a forward repair when an engine data migration prevents downgrade. Account-free workspace export and recovery remain available. A signed update drill is still open. [CEF embedding guide](https://github.com/chromiumembedded/cef/blob/23f1736/docs/general_usage.md) · [CEF license](https://github.com/chromiumembedded/cef/blob/23f1736/LICENSE.txt) · [Sight release gates](../engineering/release.md#desktop)

### Full-page PDF export

Sight’s WebKit File → Export as PDF… saves the continuous screen layout. Orbit calls CEF’s `print_to_pdf` with default print settings. These workflows produce different documents on a responsive page. Keep screen-layout export WebKit-only until Chromium can retain the page’s layout, selectable text and content below the fold across all four fixtures. A downstream engine patch for PDF capture alone would add another change to qualify on every security update. Defer that patch. [Search export](https://github.com/driceroland/Search/blob/10ed7b29db4b90f60fd9abf31355b073d2d5bec4/Sources/Search/Browser.swift#L6322-L6329) · [Orbit PDF settings](https://github.com/emilnator/orbit/blob/8dec3ea3f90287b77f262d2fe5a9bbd2c6bb7658/crates/gpui-cef/src/platform/cef/mod.rs#L1359-L1372) · [Engine qualification](https://github.com/Shreyasdbz/sight-browser/issues/41)

On arm64 macOS 27.2.1, the standalone Alloy study used a 1280 × 840 CSS-pixel viewport with Chromium 158.0.8127.89. It compared DevTools `Page.printToPDF` in three configurations. Letter paper selected the narrow column and omitted the screen-only line. Sizing paper from `Page.getLayoutMetrics` preserved the wide column. Adding `Emulation.setEmulatedMedia` with `screen` also retained the screen-only text. With that last configuration, PDFKit measured:

| Screen fixture | PDF sheets | First sheet (points, rounded) |
| --- | ---: | --- |
| Ordinary tall section | 1 | 960 × 1778 |
| 18,000 CSS-pixel section | 1 | 960 × 13,628 |
| Ordinary section with an A5 page rule and 20 mm margins | 4 | 960 × 1778 |
| Ordinary section with a forced page break | 2 | 960 × 1778 |

PDFKit found the first and last specimen text in every file. The four-file comparison measures pagination and responsive content on a real CEF window. It does not exercise Sight’s save panel or demonstrate printed output on physical paper.

To repeat, build the existing study host with the matching SDK and client as in [the native policy matrix](#repeat-the-native-policy-matrix), then run:

```sh
node testing/engine-spike/check-screen-pdf.mjs "$study/SightGrantStudy.app/Contents/MacOS/SightGrantStudy"
```

The driver selects Alloy, opens the bundled local fixture and inspects twelve exports in a disposable directory. It uses a mock Keychain and an inherited debugging pipe. Exit 2 reports fragmentation by author paper rules after the content checks pass. Exit 1 indicates a failed check or setup problem. Exit 0 means the fixture set passed and Sight’s tab, picker, private-mode and cancellation paths can enter qualification.

## Discovering and clearing stored site data

The embedded host’s cookie inventory uses the regular request context. For local storage, IndexedDB, Cache Storage and service workers, the removal operation and the list of choices have separate qualification results. [Storage issue #146](https://github.com/Shreyasdbz/sight-browser/issues/146)

The pinned Chromium implementation accepts a first-party storage key, including the scheme and port, plus an individual storage type in `Storage.clearDataForStorageKey`. In an instrumented copy of Sight on physical Apple silicon, the operation ran from a different loopback origin after the original tab had closed. The source received zero requests during removal. After normal quit and restart the source retained its cookie and had none of the four selected categories. The other port’s data and a separate named profile survived. A second removal targeted IndexedDB in the regular profile while a private tab on the same origin retained its database. This probe used an inherited test pipe, the mock Keychain and disposable profiles. [Pinned removal implementation](https://github.com/chromium/chromium/blob/158.0.8127.89/content/browser/devtools/protocol/storage_handler.cc#L681-L704)

After a cold start, the CEF sample produced different inventories from its two built-in diagnostics. The quota bucket table omitted a site that used only local storage. Settings’ All Sites list omitted a site containing only a small IndexedDB database. Its quota breakdown reported zero IndexedDB bytes. Reopening the site found the database. From a blank document, the IndexedDB and Cache Storage DevTools queries for those other sites required a matching frame. Neither loading those sites for inspection nor classifying zero bytes as empty is suitable for Sight’s cleanup sheet. On Chromium 158.0.8127.89 the same origin embedded under a different top-level site also retained its partitioned local storage and IndexedDB through first-party removal and restart. The fixture verified that the first-party page could not see either partition marker before removal. The IndexedDB follow-up below exercises removal of the embedded partition by its own key.

Each native inventory needs category presence per storage key from the regular storage partition, with an optional size independent of presence. Chromium has a local-storage usage enumerator and separate partition services for IndexedDB, Cache Storage and service workers. Qualify a metadata-only route to these services before exposing selection for closed origins. The current decision defers a downstream Chromium build for this feature and keeps privileged diagnostic pages out of the browser UI. [Partition services](https://github.com/chromium/chromium/blob/158.0.8127.89/content/public/browser/storage_partition.h#L150-L165) · [Local storage enumeration](https://github.com/chromium/chromium/blob/158.0.8127.89/content/public/browser/dom_storage_context.h#L26-L33)

Run the [engine fixture](../../testing/engine-spike/check-origin-storage.mjs) with Node 22+ on a Mac and the matching arm64 CEF sample. It creates a disposable profile, seeds loopback sites, quits between phases, and reports the origins each diagnostic missed. An improved engine can report a more complete list. The assertions check the effects of each individual removal, preservation of unrelated records and exclusion of private-only data.

```sh
node testing/engine-spike/check-origin-storage.mjs /path/to/cefclient.app/Contents/MacOS/cefclient
```

### IndexedDB disk usage for closed sites

On physical Apple silicon with CEF 158.0.6, Chromium’s IndexedDB service found a closed first-party site that All Sites omitted. Quota reported zero IndexedDB bytes. The database service reported 1,682 bytes for its backing store. A second site that had deleted its last database still held 2,094 bytes of IndexedDB files. A cache-only site, a local-storage-only site and a private-only site were absent from the regular inventory. Use the disk usage label **IndexedDB storage**. The presence of files alone cannot establish a count of live databases. Sizes are engine measurements and vary by fixture and version. [Pinned bucket enumeration](https://github.com/chromium/chromium/blob/158.0.8127.89/content/browser/indexed_db/indexed_db_context_impl.cc#L582-L641) · [Inactive bucket size](https://github.com/chromium/chromium/blob/158.0.8127.89/content/browser/indexed_db/indexed_db_context_impl.cc#L1150-L1163)

One site held a first-party database and a separate embedded database under each of two top-level sites. The diagnostic supplied three distinct storage keys. Clearing IndexedDB with one embedded key removed it from the inventory, including after restart. The embedded frame retained its local storage. The first-party database and cookie, the other embedded database and a copy in a private context all survived. Clearing the deleted database’s residual files removed that entry too. Inventory and removal made zero requests to the fixture servers. The repeatable sample above checks these boundaries. [Board issue #155](https://github.com/Shreyasdbz/sight-browser/issues/155)

A separate instrumented Sight host seeded one origin in Default and a different origin in a named profile. An unscoped DevTools diagnostic window saw neither. Asking DevTools to create the window with either of Sight’s context IDs failed. In a fixed-destination test build, opening the diagnostic through a browser created with the active profile’s actual native `CefRequestContext` listed only that profile’s origin. Switching profiles returned the other origin with zero requests to either site. This was an interactive study with mock Safe Storage and temporary profiles. The sample command above does not drive this two-profile host experiment.

The study host now creates a windowless Alloy browser bound to the sheet’s regular request context. Its only document is the built-in IndexedDB diagnostic. A fixed script extracts the serialized key, origin, embedding site and measured bytes. Unknown key encodings or an incompatible diagnostic response make the inventory unavailable. Confirmation re-enumerates the same context, clears only the reviewed keys with the IndexedDB storage type, and opens a fresh inventory. Repeat the native fixture on CEF upgrades to verify the reader contract. Local storage, Cache Storage and service worker inventories remain on [#146](https://github.com/Shreyasdbz/sight-browser/issues/146).

### Local storage for closed sites

In the pinned CEF sample, Settings found the local-storage-only origin under both embedding sites after restart. Each row contained an origin, a partition flag and a byte count. Its group identified the top-level domain but omitted the scheme. A cache-only origin also had a positive byte count with the same fields. Neither the category nor the serialized storage key was available from those rows. The quota table omitted both local-storage-only embedded keys. Chromium’s Settings handler sums usage by origin and group before publishing it. [Pinned Settings implementation](https://github.com/chromium/chromium/blob/158.0.8127.89/chrome/browser/ui/webui/settings/site_settings_handler.cc#L1384-L1439)

To test removal independently, the fixture obtained each key from the live synthetic child frame during setup, closed all pages and restarted CEF. Clearing local storage by that key preserved the selected partition’s IndexedDB value in a mixed-data control, a sibling partition, the first-party value and cookie, and private copies. Cold remeasurement and removal made zero requests to fixture sites. After restart the local-only partition disappeared from Settings while its sibling remained.

Keep local-storage selection gated. Guessing the category from usage or reconstructing a storage key from a domain could mislabel what a user is about to delete. Chromium’s internal DOM storage service provides per-key usage. The pinned public CEF headers do not expose that enumeration. Defer a downstream Chromium patch solely for this control given the ongoing cost of qualifying engine security updates. Revisit when an upstream metadata interface is available. [Engine interface](https://github.com/chromium/chromium/blob/158.0.8127.89/content/public/browser/dom_storage_context.h#L25-L37) · [Qualification #159](https://github.com/Shreyasdbz/sight-browser/issues/159)

### Service worker registrations in the cleanup sheet

In Sight’s Chromium study, a windowless reader opens the fixed service worker diagnostic in the selected regular request context. It accepts a registration event only for that context’s persistent partition path and lists HTTP(S) registration scopes. The native review freezes the storage key, scope URL and registration ID. Before removal the reader inventories that partition again and requires every selected identity to match. It sends one unregister request at a time and checks each engine status before sending the next. Refresh retains registrations that still appear after a partial failure. The native reader’s timeout ends dispatch of further commands.

The diagnostic omits the registry read status, so an empty worker list is presented as zero registrations reported. A successful removal requires a receipt for each selected registration. Chromium addresses an unregister command by scope URL and storage key. The registration ID check happens before dispatch and Chromium offers no atomic compare-and-unregister operation on that ID. The browser can register the scope again. [Pinned inventory response](https://github.com/chromium/chromium/blob/158.0.8127.89/content/browser/service_worker/service_worker_internals_ui.cc#L243-L253) · [Pinned unregister handler](https://github.com/chromium/chromium/blob/158.0.8127.89/content/browser/service_worker/service_worker_internals_ui.cc#L667-L697)

### Offline caches for closed sites

The quota table in CEF 158.0.6 identified the default and named storage buckets for each of three partitions of one origin. A storage bucket can contain databases, files and multiple named caches. The table also included a file-only site. Its rows cannot tell the cleanup sheet which buckets contain caches. The cache names query required a matching live frame even when given the full storage key and bucket name. [Quota table contract](https://github.com/chromium/chromium/blob/158.0.8127.89/storage/browser/quota/quota_internals.mojom#L9-L18) · [Cache inspector frame lookup](https://github.com/chromium/chromium/blob/158.0.8127.89/third_party/blink/renderer/modules/cache_storage/inspector_cache_storage_agent.cc#L550-L569)

In the physical Mac fixture, the quota breakdown reported zero cache bytes for an origin holding offline responses exclusively under two embedding sites. An empty named cache also reported zero. A first-party cache-only site with a response reported 512 bytes. Chromium builds a first-party storage key for this query and includes background fetch usage in the cache byte count. A positive byte count alone cannot establish a named cache’s presence or identify a cache in a specific embedded partition. [First-party query](https://github.com/chromium/chromium/blob/158.0.8127.89/content/browser/devtools/protocol/storage_handler.cc#L706-L725) · [Usage accounting](https://github.com/chromium/chromium/blob/158.0.8127.89/content/browser/devtools/protocol/storage_handler.cc#L97-L108)

Given a key captured during fixture setup, category removal cleared caches in **both** the default and named bucket under that key. The named bucket’s file, the partition’s local storage and cached responses under the other embedding survived. Keep offline caches outside the Chromium cleanup sheet until a supported metadata interface can identify the affected caches while their sites are closed. Defer a downstream engine patch for this capability. [Qualification #163](https://github.com/Shreyasdbz/sight-browser/issues/163)
