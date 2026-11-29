# Feature 2 native verification

Unsigned arm64 Debug build on an Apple M4 Pro virtual machine (`VirtualMac2,1`, 12 cores, 16 GiB), macOS 26.6.2 (25G83), Xcode 27.0 (27A266a). The test build includes `1851c86`, `14da866`, and the sidebar changes in this branch. Interactive runs used isolated profiles and synthetic loopback pages.

| Acceptance criterion | Result |
| --- | --- |
| [#17](https://github.com/Shreyasdbz/sight-browser/issues/17) · Space order and independent selections | **Pass.** Created, renamed, and reordered Spaces. Keyboard switching with Cmd-Option-Up/Down returned to each Space’s own selected tab. Moved a tab between Spaces. Portable tests verify stable IDs and valid and invalid moves. |
| [#17](https://github.com/Shreyasdbz/sight-browser/issues/17) · Pin home and close/undo | **Pass.** Pinned and unpinned, navigated a pin away from home, and returned with Cmd-Shift-H. Cmd-W retained the pin and another tab became selected. Reopening loaded the pin home. The controller test verified the realized-page count decreased by one. Ordinary Cmd-W and Cmd-Shift-T removed and reopened an ordinary tab. |
| [#18](https://github.com/Shreyasdbz/sight-browser/issues/18) · Feature 1 migration and atomic recovery | **Pass.** First native launch opened the v1 selection in Personal and preserved IDs, order, addresses, and recently closed metadata. The first navigation commit saved v2. In a separate two-Space run, a test-only rename interposer stopped Sight with a complete staged file immediately before replacing the primary. SIGKILL and relaunch preserved the previous primary byte for byte, including pin homes, group links, and both selections. Portable tests cover corrupt and future schemas and private metadata omission. |
| [#18](https://github.com/Shreyasdbz/sight-browser/issues/18) · Workspace files | **Pass.** Exported with NSSavePanel, mutated the workspace, and imported through NSOpenPanel. Cancel kept the mutated snapshot hash. Replace restored the exact exported JSON, including IDs, ordering, hierarchy, and per-Space selections. An import with a synthetic `file:` tab URL (`14da866`) showed a Workspace File error, skipped replacement confirmation, and kept the active workspace unchanged. |
| [#19](https://github.com/Shreyasdbz/sight-browser/issues/19) · Sidebar hierarchy and keyboard controls | **Pass.** With macOS Keyboard Navigation enabled and VoiceOver off, used Tab and Space to reach group controls and keyboard menus to create, rename, reorder, and nest groups and move a pin into a group. Moving the selected pin into a collapsed group expanded its ancestors. Cmd-Shift-Left/Right swapped pinned-root and ordinary neighbors and stopped at section boundaries, including a separate nested group (`1851c86`). |
| [#19](https://github.com/Shreyasdbz/sight-browser/issues/19) · VoiceOver | **Pass.** VoiceOver named the Space switcher, selected and activated pins, announced and toggled group disclosure state, and announced and opened Group Actions and Selected Tab Actions. The action-menu check exercised Control-Option-F3 and menu activation on the final build. |
| [#20](https://github.com/Shreyasdbz/sight-browser/issues/20) · Visual review and relaunch | **Pass.** Fixed indentation, selected-pin visibility, width lost at each nesting level, and the footer menu announcement. The final sidebar displayed a selected pin three levels deep at the 640-point minimum window width. Clean Cmd-Q and relaunch restored the active Space, both per-Space selections, and all ancestors of the selected nested pin. The primary recording predates the final width and footer-label fixes. Final screenshots cover both fixes. |
| [#20](https://github.com/Shreyasdbz/sight-browser/issues/20) · Automated regression suite | **Pass locally.** 15 native unit tests, 5 native UI tests, and 20 SightCore tests. SightCore line coverage was 99.75% overall and 99.65% on changed executable lines against `origin/main`. See [PR #21](https://github.com/Shreyasdbz/sight-browser/pull/21/checks) for the Linux and macOS CI results. |

## Five Spaces and 100 tabs

| Measurement | Cold median / max | Warm median / max |
| --- | ---: | ---: |
| Launch to enabled address field | 1,486 / 1,568 ms | 351 / 359 ms |
| Launch to selected fixture heading | 2,849 / 2,927 ms | 1,370 / 1,398 ms |
| Sight + WebKit physical footprint | 64.3 / 64.3 MiB | 63.2 / 63.4 MiB |
| Sight physical footprint | 37.6 / 37.8 MiB | 36.4 / 36.5 MiB |

Three cold/warm pairs. For each pair, seed a fresh `SIGHT_TEST_SESSION_PATH` with a v2 archive containing five Spaces of 20 uniquely identified loopback tabs, one nested pin per Space, and the first tab selected in each Space. Purge the macOS disk caches before the cold process launch and relaunch the same profile for the warm sample. Use the accessibility tree to detect the enabled address field and selected page heading. Sample `proc_pid_rusage` physical footprint 10 seconds after observing the heading. Count Sight and newly started WebKit GPU, Networking, and WebContent PIDs. Each launch started one WebContent process and preserved the 100 tab IDs and their order.

## Window layouts

Choose **View → Browser Layout** or open **Sight → Settings**. Vertical Tabs is the first-run layout and keeps the horizontal address and bookmarks bars beside the tab rail. Horizontal moves tabs to the top. Its Workspace button opens the existing profile, Space and pinned group controls. Full Vertical moves navigation into the rail. Click its compact address or press **Cmd+L** to edit the full address. Escape returns to the page. Home opens the local start page in the current Space and browsing mode and reuses an empty tab when available.

**Cmd+Shift+D** toggles the bookmarks bar or rail section. In Full Vertical, the disclosure control also folds and unfolds bookmarks. The shelf shows the first 40 bookmarks in library order and gives access to the complete library. Private browsing excludes regular bookmarks. **Cmd+B** toggles auto-hide in either layout with a rail. Move to the left edge or activate **Reveal Tab Rail** to use the hidden rail. **Hide Tab Rail** dismisses it. The app retains the chosen layout and bookmark and rail preferences across launches.

## Side-by-side tabs

Select the tab you want on the left. In **Browser → Split Tab With**, choose a second tab from the same Space and browsing mode. Each pane keeps its own page and navigation history. Click in either pane to direct the address field, Back and Find there. **Control+Cmd+Left** and **Control+Cmd+Right** move focus between panes. Drag the divider to change how much space each page gets.

To add a third or fourth page, choose **Browser → Add Tab to Split**. The new page appears beside the focused pane. **Move Pane Left** and **Move Pane Right** (Control+Shift+Cmd+Left or Right) change its position. **Remove Pane from Split** returns the focused page to an ordinary tab and keeps the others together. Control+Cmd+Left and Control+Cmd+Right step through the panes in their displayed order.

Choose **Browser → Separate Split Tabs** to return to one page and keep every tab. Selecting an unrelated tab hides the group. Selecting any member brings it back. Regular groups and divider positions restore with their Space and travel with offline workspace exports. Private groups last for the current private session.

With VoiceOver, interact with the Split View scroll area. Move right through the pane buttons and dividers. Each button announces the page title, origin and position. On a divider, use VO+Shift+Down to interact and VO+Right or VO+Left to adjust the adjacent panes. VO+Shift+Up leaves the divider. Press VO+Space on a pane button to focus its page. After removing the focused pane, the scroll area announces the surviving page and its new position. [Apple’s control instructions](https://www.apple.com/uk/voiceover/info/guide/_1122.html)

## Sidebar sizing

Drag the divider between the workspace and the page, or focus it and press Left or Right to resize in 16-point steps. Double-click the divider to return to 222 points. Sight saves the width as an app preference so switching Spaces or profiles preserves the layout. A narrow window reserves 400 points for browsing and temporarily limits the sidebar. The available range at the 640-point window minimum is 190–231 points. At wider sizes the sidebar can grow to 440 points.

On arm64 macOS 27.2.1 the native splitter exposed its role, label, width in points, and both adjustable actions. Shift+Tab from the address field reached it. At 640 points the effective width was 231. A further accessibility increment at that limit preserved the 430-point preference when the window widened again. Space, group and tab controls fit, including an operable group disclosure. SwiftUI reported the root disclosure’s accessibility frame 12.5 points past the window edge; the visible chevron responded inside the window. This run exercised the macOS accessibility interface without checking spoken VoiceOver output.

## Sidebar row reordering

Drag a tab onto a sibling to take its position within ordinary tabs, root pins, or one pinned group. Drag a group by its label onto another group with the same parent. The destination outline identifies eligible rows. The selected tab, group membership and the positions belonging to other sections are preserved. Cmd-Shift-Left/Right moves the selected tab one position. Group Actions provides Move Group Up and Move Group Down. Use the existing menus for intentional changes of Space or parent.

The native drag source keeps the row identity in Sight. The drag pasteboard contains an empty marker. Reordering requires sibling rows in the same window, profile and Space, and the session rechecks both rows before saving. Ordinary tabs also support [moving to another window](feature-1-session.md#opening-and-restoring-windows).

Exact macOS 15.4 and signed distribution were outside this run. The VM figures describe the fixture workspace and leave release budgets on physical Apple silicon open.

## Naming tabs and pins

Choose **Rename Tab…** from a tab’s context menu or Selected Tab Actions. The name follows the tab as you browse. Cmd+K finds it by either its chosen name or the current page title. Clear the name to restore the usual label.

Ordinary tab names restore with the device’s session. A pinned tab’s name travels with its saved home through the workspace folder, so each device can keep browsing its own page under that name. Private tab names last for the private session.
