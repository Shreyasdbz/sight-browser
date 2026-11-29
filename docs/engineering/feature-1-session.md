# Feature 1: local test and profiling guide

Sight targets macOS 15.4+ on Apple silicon and restores regular windows on the Mac that opened them. Session files contain the last committed public tab URLs, titles, order, selection and recent closes; they never contain private tabs. A force-quit restores the last completed atomic write, not an in-flight navigation. A corrupt original is preserved; if a previous snapshot can be recovered, the app clearly labels the session read-only. The app does not resume form data or network connections.

## Opening and restoring windows

Choose **File → New Window** (Cmd+N) to open a regular window in the foreground window’s profile and Space. The new window starts with one blank ordinary tab and the Space’s saved pins. Cmd+Shift+N opens a private tab. Cmd+W closes the selected tab and Cmd+Shift+W closes its window. Quit restores the open regular windows. Closing the final window also preserves its regular session for the next launch.

Sight stores open window IDs and their last successfully opened regular profiles in `open-windows.json` alongside the device-local session data. The original window keeps its existing session files. Additional windows keep separate snapshots under each profile’s `Windows` directory. A close is recorded before removing the closed window’s additional snapshots across profiles. Interrupted cleanup retries on launch. If Sight cannot read the window list, it reports the problem and preserves the file. [Native and recovery checks](quality.md#opening-and-restoring-browser-windows)

Use the tab’s menu to **Move to Window** or **Move to New Window**. The File menu offers the same commands for the selected tab. The destination selects the moved page with its live form and Back history. Existing windows keep their other tabs. A new window replaces its initial blank with the moved tab. A source window left empty opens a blank tab. Destinations are regular windows in the same profile. Private tabs, pins, extension pages and local files stay in their window.

Drag an ordinary tab onto the page or sidebar of another eligible window to move it there. Release it outside Sight’s windows to open a new window at the pointer. Escape cancels the drag. Dropping on a private window or a window in another profile leaves the tab in its source. Within the original window, dropping on a sibling reorders the tabs and dropping on a page edge changes the split.

The session store can transfer an ordinary tab between two windows in one profile. Before committing it compares each live session with the saved regular session. A stale or read-only window prevents the move. The store writes both resulting regular snapshots into a device-local journal, then installs them as the primary and recovery snapshots of the two windows. A restart can read the committed journal directly if the disk is still full. Later writes finish installing it first. This resets both participants’ recovery snapshots to the point of transfer so recovering either window retains the same tab owner. [Window transfer qualification](quality.md#moving-a-live-page-between-windows)

## Opening links in tabs

Command-click a web link to open it in the current Space and continue reading the source page. Shift-Command-click selects the destination tab. Both inherit the source tab’s regular or private session. The experimental Chromium host can start a background page when its native view first mounts. [Search’s modified-link behavior](https://github.com/driceroland/Search/blob/10ed7b29db4b90f60fd9abf31355b073d2d5bec4/Sources/Search/Browser.swift)

## Reloading a page from the origin

Press **⌘⌥R**, choose **Browser → Reload Page From Origin**, or search for **hard reload** in the command palette. The browser asks the active web page’s engine to revalidate its resources and keeps its Back history. The command is available on loaded regular and private web pages. **⌘R** performs an ordinary reload and **⇧⌘R** toggles Reader. [Search’s keyboard binding](https://github.com/driceroland/Search/blob/10ed7b29db4b90f60fd9abf31355b073d2d5bec4/Sources/Search/Shortcuts.swift#L242)

## Closing multiple tabs

Use **File → Close Other Tabs** or open a tab’s context menu to keep that tab and its split partners. **Close Tabs Below** in a vertical layout and **Close Tabs to the Right** in a horizontal layout close the ordinary tabs after the last visible member of that split. Both commands apply to the reference tab’s Space and browsing mode. Pins retain their current page. If the active tab closes, focus returns to the reference tab. **⌘⇧T** reopens recently closed regular web tabs one at a time, in their original positions.

## Selecting tabs by number

Use **⌘1–8** to select a tab by position in the current Space. **⌘9** selects the last tab, including when more than nine are open. These commands are also under **Browser → Select Tab by Number**. In horizontal layout, count from the left. In either vertical layout, follow the rail from top to bottom, including pin tiles and tabs inside expanded groups. Collapsed groups, group headings and bookmarks do not take a number. Zen uses the same order with the rail hidden. [Orbit’s sidebar order](https://github.com/emilnator/orbit/blob/8dec3ea3f90287b77f262d2fe5a9bbd2c6bb7658/app/src/browser/folders.rs#L505-L515)

## Returning to recent tabs

Tap **Control-Tab** to return to the last tab used in this Space. Tap it again to switch back. Hold Control to see the chooser, then use Tab or Shift-Tab to move forward or backward. Release Control to open the highlighted tab or press Escape to keep reading the current one. **Browser → Switch to Last Used Tab** performs a single switch.

The chooser uses titles already in memory. Previously visited tabs come first, followed by other open tabs in the Space. A pin received from another device joins the list after you open it here. From a regular tab, private entries appear as “Private Tab.” Recency stays on this Mac for the life of the app. [Search’s held-key gesture](https://github.com/driceroland/Search/blob/10ed7b29db4b90f60fd9abf31355b073d2d5bec4/Sources/Search/TabSwitcher.swift) · [Orbit’s previous-tab command](https://github.com/emilnator/orbit/blob/8dec3ea3f90287b77f262d2fe5a9bbd2c6bb7658/app/src/browser.rs#L5010-L5020)

## Links from other Mac apps

Sight accepts HTTP and HTTPS links from macOS. Use **Sight → Make Sight the Default Browser…** to ask the system to send web links to this copy of Sight. The command checks both scheme handlers after the request. A first launch otherwise uses the usual startup workspace. A running window opens links in its selected Space and profile. Selecting a private tab also makes incoming links private.

An incoming link reuses a pristine blank tab or opens a new tab. A link received during restore waits for the workspace. The previously selected page can stay dormant. Only a web URL can enter through the system handler. File URLs, credentials in the URL and other schemes are rejected.

## Linux

```sh
swift --version
swift build --package-path packages/sight-core
swift format lint --strict --recursive packages/sight-core/Package.swift packages/sight-core/Sources packages/sight-core/Tests
swift test --package-path packages/sight-core --enable-code-coverage
```

CI uses the official `swift:6.2.3-jammy` image. SightCore’s `Package.resolved` pins its public dependencies. Linux cannot compile or run the macOS app.

## macOS

Use an Apple silicon Mac and Xcode 16.4 for the CI configuration. Run native builds, tests and archives through `tools/xcodebuild-sight`. The wrapper selects system Git, disables Git credential helpers and interactive prompts, and selects Xcode’s `netrc` package credential provider to avoid GitHub Keychain prompts. Sight’s public packages need no credentials. A fresh checkout fetches the committed revisions. Cached checkouts skip remote updates. Pass signing options to the wrapper as usual.

When changing package requirements, update the Xcode project’s `Package.resolved` and the SightCore lockfile together. Their origin hashes belong to different roots. CI compares their package identities, locations and revisions.

For automated tests, start the loopback fixture server with a disposable **untrusted** test certificate; do not install it in your trust store. Run the test command from the repository root in another terminal.

```sh
fixture="$(mktemp -d)"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
  -keyout "$fixture/test.key" -out "$fixture/test.crt"
python3 tools/serve-browser-fixtures.py --tls-cert "$fixture/test.crt" --tls-key "$fixture/test.key"
```

```sh
tools/xcodebuild-sight \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test
```

The Xcode scheme contains both `SightTests` and `SightUITests`. For native review, run the app in Xcode and open `http://127.0.0.1:8765/index.html`. Verify navigation, the displayed committed origin, and the error when a scheme is refused. Exercise Cmd-L/T/W/Shift-T, Cmd-Option-Left/Right to select and Cmd-Shift-Left/Right to reorder. Test Japanese or another composition IME, VoiceOver tab selection and focus, and window close, clean quit, and forced termination with a saved session. Confirm valid HTTPS with a trusted fixture separately: the CI TLS fixture proves rejection of an untrusted certificate, not successful use of a trusted one.

## Baseline for #7

Unit tests assert that a 1-, 20- or 100-tab restore initially allocates only the selected WebKit view. On a dedicated reference Mac, run matching dormant-tab and loaded-tab workloads before setting absolute resource budgets. Use Instruments **Points of Interest** for the `com.sightbrowser.Sight` subsystem's `RestoreWindow` and `RealizePage` intervals. Start from a clean session directory per size and use the loopback fixtures so external network variance is not counted. A debug build accepts an isolated directory in `SIGHT_TEST_SESSION_PATH`.

Record machine, macOS build and commit. For each size record cold and warm time from launch to responsive chrome, first requested URL to visible content, and switch latency for cold and already-realized tabs. After 30 idle seconds, capture physical footprint and background CPU from Sight plus attributable WebKit WebContent, Networking and GPU helpers; record which processes were counted. Use at least five runs and report median and tail. Compare to the agreed baseline on that hardware before applying the [10% regression review trigger](quality.md#quality-gates). Hosted CI validates lazy construction, not reference-machine resource budgets.

### Apple silicon VM baseline, 2026-11-27

Unsigned arm64 Debug at `1b17ebd` on Apple Virtual Machine 1 (`VirtualMac2,1`), Apple M4 Pro (Virtual), 12 cores and 16 GiB RAM, macOS 26.6.2 (`25G83`), Xcode 27.0 (`27A266a`). Each cell is the median / maximum of five samples. The maximum is the observed tail for this sample size.

| Tabs | Cold launch → chrome (ms) | Warm launch → chrome (ms) | Cold launch → content (ms) | Warm launch → content (ms) | Cold first GET → content (ms) | Warm first GET → content (ms) | Switch to dormant (ms) | Switch back to realized (ms) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1,369 / 1,822 | 247 / 295 | 2,680 / 3,176 | 1,278 / 1,341 | 267 / 293 | 101 / 109 | — | — |
| 20 | 1,341 / 1,787 | 278 / 311 | 2,686 / 3,264 | 1,380 / 1,412 | 266 / 283 | 106 / 110 | 106 / 112 | 16 / 16 |
| 100 | 1,467 / 1,813 | 309 / 318 | 2,746 / 3,152 | 1,275 / 1,389 | 280 / 284 | 119 / 122 | 124 / 146 | 39 / 51 |

| Tabs | Cold `RestoreWindow` (ms) | Warm `RestoreWindow` (ms) | Cold first `RealizePage` (ms) | Warm first `RealizePage` (ms) |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 265 / 282 | 84 / 92 | 114 / 119 | 20 / 23 |
| 20 | 268 / 277 | 93 / 107 | 113 / 126 | 21 / 46 |
| 100 | 283 / 364 | 85 / 97 | 122 / 161 | 19 / 26 |

One additional cold/warm launch pair at each of 1 and 20 tabs supplied missing signpost samples. `RestoreWindow` includes the initial `RealizePage` interval.

| Tabs | Dormant workload (MiB) | Loaded workload (MiB) | Dormant CPU (% of one core) | Loaded CPU (% of one core) | WebContent count, dormant / loaded |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 67.6 / 67.7 | same workload | <0.001 / <0.001 | same workload | 1 / 1 |
| 20 | 69.6 / 69.8 | 352.1 / 369.7 | <0.001 / 0.001 | 0.002 / 0.009 | 1 / 20 |
| 100 | 79.3 / 79.4 | 1,670.3 / 1,670.7 | <0.001 / 0.001 | 0.001 / 0.002 | 1 / 100 |

Across the 20- and 100-tab sizes, incremental footprint was 0.10–0.12 MiB per dormant tab above the one-tab median. Loading the remaining tabs added 14.9–16.1 MiB per additionally loaded tab on these fixtures.

To reproduce, seed each launch pair in a new `SIGHT_TEST_SESSION_PATH` with version-1 metadata, unique stable tab IDs, numbered copies of the two loopback fixture pages, `Cache-Control: no-store`, and tab 1 selected. Purge macOS disk caches before each cold launch, then relaunch the same app and profile for the warm sample. Time process launch to an enabled address field and the selected WebKit heading in the accessibility tree. Use the fixture server’s first GET timestamp for request-to-content timing. Measure tab activation to the new heading, first from tab 1 to dormant tab 2, then back to the realized tab 1. Open each remaining tab for the loaded workload. Check that the original tab metadata and order survived.

Take the first footprint sample after 30 seconds idle and a second CPU reading five seconds later. Sum `proc_pid_rusage` physical footprint for Sight and the new WebKit WebContent, Networking, and GPU PIDs relative to the prelaunch process list. Each sample contained one Sight, one Networking, and one GPU process. Dormant runs requested just the selected fixture before switching.

Proposed regression budgets for comparison on this VM are 110% of each five-run median for latency and footprint, idle CPU at or below 0.1% of one core, and one initial WebKit view before any dormant tab is selected. Establish agreed release budgets by repeating on dedicated physical Apple silicon at the supported OS versions.
