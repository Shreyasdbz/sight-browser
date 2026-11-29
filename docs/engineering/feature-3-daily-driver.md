# Feature 3 daily-driver verification

Use an unsigned Apple silicon debug build and a fresh app state or disposable macOS user. Start the [loopback HTTP/TLS fixture server](../../tools/serve-browser-fixtures.py) and run the shared Sight Xcode scheme's unit and UI tests. [Issue #28](https://github.com/Shreyasdbz/sight-browser/issues/28) tracks the interactive exit evidence.

| Surface | Automated check | Native exit check |
| --- | --- | --- |
| Profiles and private tabs | Distinct WebKit cookie stores, private teardown, separate workspace restore, private-mode accessibility label and relaunch. | Repeat across two named profiles with local storage and service workers. Switch with only the keyboard and VoiceOver. Confirm the Default profile can still restore an existing Feature 2 workspace. Named profile deletion and shared-profile windows are not implemented. |
| Camera and microphone | Permission input matches the selected, committed top-level origin; cross-origin and background contexts, deny, and selection changes do not grant. Revocation invalidates pending consent and preserves Back/Forward history. | Use a trusted fixture and physical camera/microphone. Exercise browser consent and macOS system denial independently, cross-origin iframe and background requests, navigation during consent, and Revoke Camera and Microphone Access. Confirm capture ends and a subsequent request prompts again. No remembered browser grant is written to disk. |
| Downloads | Authenticated loopback attachment, duplicate destination rejection, cancelled picker, write failure and private list teardown. | Use the actual destination sheet, cancel a slow transfer, test quarantine/metadata on the saved file and check that no file auto-opens. WebKit transfers are session-only and cancel on profile switch. The [Chromium study](../research/chromium.md#saving-attachments-in-embedded-chromium) has a separate regular-history retention gate. Private downloads explicitly saved to disk remain after private mode ends. |
| Local library and utilities | History and bookmark separation, regular-only persistence, private guards, removal, WebKit text search, and zoom/reset. | Check Find focus and next/previous matching, bookmark add/open/remove, history deletion, and menu and sheet accessibility. Typing in Find selects the first match after a short pause. Toggle **Match case** or press **Option+Cmd+C** in Find to search with exact capitalization. Closing Find resets the option. Return or Cmd+G advances. Shift+Return in the Find field or Cmd+Shift+G steps back. Escape and Close Find return keyboard input to the displayed page. Editing the query or closing Find clears its pending steps. [Chromium Find](../research/chromium.md#find-in-the-displayed-chromium-tab) reports the active ordinal but still needs viewport scrolling. WebKit keeps zoom on the displayed view. The [Chromium study](../research/chromium.md#page-zoom-and-private-profiles) remembers site zoom in its own regular profile. |

Choose **Duplicate Tab** from a web tab’s context menu to open its address in a fresh tab in the same Space and browsing mode. The File menu and Cmd+K duplicate the selected tab. A copy opens next to its source. For a pinned source, it opens at the start of the ordinary tab list. The original keeps its navigation history, and the copy starts its own.

## Command palette and Reading List

Press **Cmd+K** or choose **Browser → Command Palette…**. Type a tab title, site, address, words from a loaded page, a bookmark or an action. Use the arrow keys and Return to activate a result. Escape returns to the page. Choosing a tab switches to its Space. Choosing a bookmark opens it in a new tab. An address or web search goes through the same submission as the address field. **Cmd+L** opens that field directly.

In a regular window, Cmd+K also finds open web tabs in other regular windows of the same profile. The result shows the owning window and Space. Return brings that window forward and selects the existing page. If the same pin is open there, its live tab precedes an equally matching **Saved Pin** in this window. Local files and private tabs stay within their own window’s search.

**Add Bookmark** and **Add to Reading List** save the selected regular page in the current profile. Find saved reading entries in **Library → Reading List**. In **Settings → Command Palette**, give the current site Cmd+K or remove a previous exception. The exception applies to the displayed origin, including a nondefault port. The Browser menu still opens the palette. Exceptions set in private tabs expire when the last private tab closes or the profile changes.

Search spans the current profile’s Spaces. Dormant tabs contribute their saved titles and addresses. Loaded regular HTML pages can contribute a short excerpt of main-frame text captured after navigation. Form controls, editable regions, hidden subtrees and embedded frames are excluded. Excerpts and queries stay in memory. Private mode searches private tab titles and addresses and offers explicit address or web search. Typing a query does not send it to a search provider.

### Share a page to Notes or Reminders

With a regular page loaded, choose **File → Share Page…** or press **Cmd+K** and search for **Notes** or **Reminders**. Choose **Share Page…** to preview the committed web address in the macOS share picker. Pick a destination and complete or cancel its composer. An unsubmitted address draft stays in the address field. The picker receives a single URL, including its query and fragment.

In Split View the picker uses the selected pane’s address. macOS determines which destinations are available on each Mac. Private tabs keep sharing disabled. Sight uses the system picker for this handoff, following Search’s File menu workflow. [AppKit sharing picker](https://developer.apple.com/documentation/appkit/nssharingservicepicker) · [Search’s implementation](https://github.com/driceroland/Search/blob/10ed7b29db4b90f60fd9abf31355b073d2d5bec4/Sources/Search/Sharing.swift)

## Managing website data

In a regular tab, choose **Browser → Manage Website Data…** or search for **Manage Website Data** with Cmd+K. The sheet names the profile it will change. WebKit groups stored data by site, which can include several subdomains. The category chart counts how many site groups hold each type of data. One site can appear in several counts.

WebKit does not report a byte total for an entire site group or an individual data category. Where an open regular page supports it, Sight displays WebKit’s estimate of that origin’s quota-managed storage. The estimate applies to one scheme, host and port and can include rounding. Opening or refreshing the sheet leaves dormant tabs asleep.

Filter by site and select individual categories. Tab and Shift+Tab move through the filter and checkboxes, and Space toggles the focused category. **Review Selection…** lists the selected site groups and categories and describes the effects. For example, clearing cookies may sign you out, and clearing databases can discard locally saved work. **Cancel** returns to the inventory with your selections. **Clear Selected Data** (Cmd+Return in the review) applies the reviewed choices to the named profile, then reads the store again. If a category still appears, Sight keeps it selected for another review. An active site can recreate data.

In the embedded Chromium development host, **Chromium Website Data** shows the current regular profile’s cookies, IndexedDB storage and reported service worker registrations, including closed sites. Separate charts rank cookie domains by count and database storage by measured bytes. The list distinguishes a site’s first-party database storage from data it keeps when embedded under another site. Select an individual scope to clear all IndexedDB data under that storage key. Selecting a leading-dot cookie domain clears its shared cookies. Each host-only domain has a separate checkbox. Each service worker checkbox names the registration’s scope URL and embedding site. Confirming unregisters the selected scopes. A site may register again when visited. If an inventory fails, the sheet identifies the unavailable category and offers Refresh. Chromium cleanup omits local storage and offline caches because their closed-site inventories cannot identify the exact category and partition. [Local storage qualification](../research/chromium.md#local-storage-for-closed-sites) · [Offline cache qualification](../research/chromium.md#offline-caches-for-closed-sites)

## Managing tab memory

Choose **Browser → Manage Tab Memory…** or search for **Manage Tab Memory** with Cmd+K. The chart measures Sight’s own process across profiles. WebKit runs pages and other services in separate processes. The tab counts show how many tabs you can release, how many are protected and how many are already dormant in the current profile and browsing mode.

Filter by tab or Space, select inactive tabs and choose **Review Selection…**. The review lists each tab that will reload when you next select it. Cancel keeps the selection. **Release Selected Tabs** (Cmd+Return) checks each document again. A page you selected, edited or reloaded during review stays open. Sight keeps pages with active loads, downloads, media, capture or content it cannot inspect, and leaves private pages loaded. Opening the panel leaves dormant tabs asleep.

For one background tab, open its row menu and choose **Put Tab to Sleep…**. Sight checks that document and shows its title before you confirm. Cancel leaves it running. If a page contains unsaved edits, the review explains why it will stay awake. The action is available for loaded, inactive regular WebKit tabs.

Releasing a tab keeps its place in the workspace. Sight holds WebKit history, zoom and the main document’s scroll position in memory for the next visit to that tab. Reloading can discard other page state. Closing the tab or switching profiles discards its snapshot. Before and current host measurements can rise or fall as Sight runs.

## Exporting a page as PDF

On a loaded WebKit page, choose **File → Export as PDF…** to save the full page in its screen layout, including content below the window. In Split View the command uses the focused pane. In Reader it exports the article as displayed. The save panel suggests the page title in regular browsing and “Private Page” in private browsing. To paginate for paper, use **File → Print…** (Cmd+P).

## Floating video

With a video visible on the selected web page, choose **Browser → Float Video**, or search for **Picture in Picture** in Cmd+K. Sight moves the current player to a resizable floating window. Its video controls work there. You can switch to another tab or Space while watching. **Return to Tab** brings the source tab forward. Closing just the floating window keeps the currently selected tab in front.

Sight considers loaded, visible videos in the main document and prefers a playing video. Embedded players, pages in Reader, and videos that opt out of picture-in-picture are outside this path. A page with no eligible player stays open and displays an explanation. Closing the source tab, navigating its document, or switching profile or browsing mode dismisses the window. Private tabs use the same generic window title.

## Reading articles

Choose **Browser → Show Reader**, click the document button beside the address field, or press **Cmd+Shift+R**. The address and origin remain visible. Reader uses the loaded page, retains headings and web links, and displays descriptive image text when available. Find, zoom and print target the reading view. Press the shortcut again or click **Hide Reader** to return to the same page and scroll position. Following a web link opens it in that tab.

Reader works in regular and private tabs. If the page has no identifiable article, Sight leaves it open and shows a short explanation. Reader does not persist article copies or fetch a separate article feed.

## Importing bookmarks

In a regular profile, open **Library → Bookmarks** (Cmd+Shift+B) and choose **Import Bookmark HTML…** (Cmd+Shift+I). The preview shows the destination profile, new addresses and their folder paths, duplicate count, and entries skipped because they lack an eligible web address. Import adds the reviewed entries in file order. Existing bookmarks keep their titles and places. Equal folder names under different parents retain their paths. The library displays folders as breadcrumbs on bookmarks. Empty folders have no entry in the library.

**Undo Last Import** (Cmd+Z with the bookmarks list focused) in the same profile removes the latest imported batch, including after quitting and reopening Sight. Saving a bookmark again keeps it when the batch is undone. A failed disk write leaves the previous bookmarks and undo action available for retry. The importer accepts local bookmark HTML up to 32 MiB, parses it offline, and limits the expanded title, URL and folder data to the same size.

## Clipboard commands

Use **Copy Address** (Cmd+Shift+C) to copy the selected tab’s last committed web address while editing a draft. **Browser → Copy Clean Link** removes known campaign fields and keeps the remaining query fields and fragment in their original encoding. Links with recognized signature or authorization fields are copied in full. Both commands put text and a URL on the clipboard. A private tab requests a device-local clipboard.

**Paste and Go** (Cmd+Option+Return) reads the clipboard when invoked. It accepts a web address or search text using the same rules as Return in the address field. Empty or non-text clipboards leave the draft alone.

## Platform constraints

- The app-mediated media permission path covers camera and microphone. Public WKUIDelegate geolocation mediation is not available on the minimum SDK/OS; this feature does not promise location, website notifications, or a general browser permission API.
- Passkeys and platform credential integration are **not verified**. Do not infer availability from Safari or these unsigned tests; see the [platform feasibility gates](../research/platform.md#platform-feasibility-and-spike-gates).
- In the Chromium development host, use **Mute Tab** or **Unmute Tab** on a live tab row or in its actions. A background tab keeps playing at its current position while muted. [Tab audio and engine coverage](../research/chromium.md#tab-audibility-and-output-mute)
- Unencrypted audio/video and device capture depend on the OS, WebKit, codecs and permissions. DRM playback, including FairPlay site compatibility, is **not verified**; there is no Widevine support claim or work-around.

In the exit report include the app SHA, OS build (minimum 15.4 and current supported system), hardware, actual fixture outcomes and any deviation. Separate interactive observation from CI results. Do not record site data or consent fixture secrets.

## Apple silicon verification

The full local Xcode suite, performance sample, and final desktop recording used app revision `e2e7859d5f5051ec06737e5c9d9db47cbc65919a`. The environment was macOS 26.6.2 (25G83) and Xcode 27.0 (27A266a) on an Apple M4 Pro VM (`VirtualMac2,1`, 12 vCPUs, 16 GiB). Desktop checks used an isolated session directory and a disposable bundle identifier so WebKit started with independent data. The HTTP and untrusted TLS servers ran on loopback. Exact macOS 15.4 remains open.

The final desktop pass repeated private browsing, per-profile libraries, minimum-width layout, and the delayed background attachment. The ordinary attachment, keyboard Find and zoom, and media checks were run on `f1771fb`. VoiceOver evidence covers the specific actions below. Full per-control VoiceOver coverage, including consent and active download cancellation, remains open.

| Criterion | Native result |
| --- | --- |
| Named profiles | **Pass.** Alpha and Beta independently held local storage and cookies. A service worker registered in Alpha was absent from Beta. Alpha recovered its local storage and worker after restart. Profile switching worked with the keyboard and VoiceOver. |
| Private tabs | **Pass.** A private visit stayed out of History and Cmd-Shift-T, and Cmd-D created no bookmark. With a marked private page open, the real export sheet produced an archive containing only the two regular tabs. Clean Cmd-Q and relaunch restored those two tabs. VoiceOver announced Private and the selected private tab. Closing the last private tab cleared its Downloads entry. The file explicitly saved to disk remained. The next private session started with empty cookies and local storage while the regular profile retained its own state. |
| Camera and microphone | **Blocked by absent devices.** The loopback requests returned `OverconstrainedError` before the Sight consent sheet. The VM exposed zero devices. The Revoke Camera and Microphone Access command preserved the existing document. Actual consent, macOS privacy denial, stopping a live stream, and prompting again after revocation remain open. |
| Downloads | **Pass for the checked transfer actions.** An authenticated attachment used the real save sheet. The saved file carried `com.apple.quarantine` and stayed closed. Confirming Replace in the macOS sheet for an existing file ended in “Could not save” and preserved the original bytes. Keyboard cancellation stopped a progressing transfer. WebKit left a 2,031,616-byte partial file at the selected destination. VoiceOver opened Downloads and read the filename and Saved status. |
| History and bookmarks | **Pass.** Alpha and Beta showed separate entries in both native sheets. Cmd-Y opened History. Activating an entry opened its URL in a new tab. VoiceOver removed a History entry, and the deletion held after relaunch. Cmd-D saved a bookmark. Cmd-Shift-B opened Bookmarks, and VoiceOver announced its title and URL, opened it in a new regular tab, and removed it. |
| Find and zoom | **Pass for the checked controls.** Cmd-F focused Find. Return advanced between matches and Tab/Space activated Previous. An unmatched query showed “No matches,” which VoiceOver reached before activating Close Find. Cmd-=, Cmd--, and Cmd-0 enlarged, reduced, and reset the page. VoiceOver named all three zoom commands. |

Repeated attachment links had opened the save sheet while showing a false page-load error. The patch in `f1771fb` handles WebKit's policy interruption as part of the download handoff. The repeated-link XCTest failed on the prior build and passed after the fix. The patched desktop build passed save, existing-destination rejection, and slow-transfer cancellation. On `e2e7859`, switching tabs during a delayed attachment prevented the save sheet and transfer from starting. Returning to the original tab showed Reload and the committed source page.

### Visual review

At the 640-point minimum, Sight's Find bar and Library sheet fit without overlap or clipped controls. Compared with Arc and Dia's published sidebar and profile layouts, Sight's fixed sidebar leaves less room to read the address and page at narrow widths. A collapsible or resizable sidebar and a searchable library with more room for long titles are larger polish items. The comparison used the public references and the native Sight window. [Arc](https://arc.net/) · [Dia](https://www.diabrowser.com/)

### Launch and memory

The Default profile restored a seeded Feature 2 v2 workspace with two Spaces, ten tabs, and nested pinned groups. The saved tab IDs, order, selections, group links and pin homes matched the seed. The selected loopback page loaded and each run started one WebContent process.

| Run | Enabled address field | Selected fixture heading | Sight footprint | Sight + WebKit footprint |
| --- | ---: | ---: | ---: | ---: |
| Cold, one after purging disk caches | 1.73 s | 3.37 s | 37.5 MiB | 64.1 MiB |
| Warm, median of three | 380 ms | 1.44 s | 35.8 MiB | 62.6 MiB |

Timing starts at process launch and uses native accessibility readiness. Footprint is sampled five seconds after the heading and includes the attributable GPU, Networking and WebContent processes. This VM sample uses a ten-tab workload and serves as a spot check.

### Automated checks

- **Local Xcode at `e2e7859`.** 25 unit tests and six XCUITests passed with zero failures or skips, including `testBackgroundAttachmentEndsLoadingWithoutStartingADownload`, repeated attachment clicks, restored-history deletion, and private-tab relaunch. The first run passed all unit tests but timed out waiting for macOS to authorize UI automation. The full rerun passed after approval. Xcode reported 75.99% line coverage for `Sight.app`.
- **Local SightCore.** 25 tests passed. Line coverage was 99.58% overall and 99.46% on lines changed relative to `origin/main`. Strict Swift format checks passed for the package.
- **Hosted checks.** GitHub Actions billing blocked Linux and macOS CI for [PR #29](https://github.com/Shreyasdbz/sight-browser/pull/29). The local results above use the latest code from the PR for this verification.


## Full-vertical workspace

Choose **Settings → General → Browser layout → Full Vertical**. With a fixed rail, the traffic lights and navigation share the top row. Click the compact address or press Cmd+L to edit. The committed origin stays visible. Root pins appear as tiles above ordinary tabs and collapsible pin groups. The current Space, library and settings sit below the scrolling list. The workspace menu includes profiles, new Spaces and groups, selected-tab actions, export and import.

A tile uses the pin’s saved label or hostname for its initial. Once a regular WebKit pin visits its home origin, it can display the page’s declared raster icon. Sight caps image input and resolution, omits request credentials and referrers, and skips third-party URLs, redirects, private pages and dormant tabs. Cmd+B toggles rail auto-hide. Cmd+Shift+D toggles bookmarks.

### Zen mode

With **Full Vertical** selected, press **Cmd+B** or choose **Enter Zen Mode** from the Browser menu. The page fills the window beneath the native close, minimize and full-screen controls. Move the pointer to the left edge or press **Cmd+Option+B** to reveal the rail. Escape returns keyboard focus to the page. Press **Cmd+L** to see the address and committed origin. The revealed rail and address overlay identify private browsing. **Cmd+K** opens the command palette on sites where Sight owns that shortcut. **Cmd+B** returns to the fixed rail. The green control toggles macOS full screen independently of Zen mode.
