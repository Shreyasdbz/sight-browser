# Quality gates

This policy applies as each feature lands. For each change test the nearest public behavior and add a regression reproducing any failure. Never lower a coverage floor silently.

| Layer | Required checks and fixtures |
| --- | --- |
| Portable unit/property | Domain transitions, navigation parsing, invalid inputs, identity/order, snapshot recovery, schema migrations, merge permutations; inject deterministic dates, IDs and filesystem effects. |
| Integration | Real local fixture server, real filesystem and app-owned WKWebView: redirects/popups, permission outcomes, content termination, downloads, profile/extension isolation. Test actual container/entitlement paths separately in staging. |
| UI and accessibility | XCTest keyboard and mouse workflows, focus/back/escape/IME, reopen after quit or crash, screenshot evidence for changed surfaces, reduced motion/contrast, VoiceOver manual pass for critical screens. Let iOS use touch-first fixtures when approved. |
| Performance | Record cold/warm shell startup, first navigation and switch latency, total attributable memory, packaged size and idle/background CPU. Pin Mac model, OS and test pages; sample repeated runs with median/tail, fresh profiles and 1/20/100 active/dormant tabs. Determine launch budgets before Feature 1 exits; flag >10% median regression versus agreed baseline on dedicated hardware for review, not noisy hosted runners. |
| Persona/agent evals | (1) keyboard-heavy multitasker restores work, (2) heavy tab user never loses a dormant tab, (3) developer asks local MCP for approved context, (4) privacy-sensitive user declines AI/context. Add adversarial page instructions and permission denial as deterministic negative fixtures. Record task outcome, unintended writes/data, allowed tool calls and time. |
| Migration/recovery | Prior and corrupt snapshots, disk full/permission failure, interrupted atomic write, downgrade/newer schema, account switch, offline/out-of-order sync, tombstones and long-absent device restore. Benchmark a backup restore before enabling hosted data writes. |

## Thresholds and evidence

- Enforce **≥85% line coverage** for portable domain/persistence packages and **≥90% changed-line coverage** for new portable code. Enforce **≥95% line coverage** for separately testable authorization/permission/privacy policy and require named negative tests for each allow/deny boundary regardless of coverage. No coverage target substitutes for explicit migration, restore or system integration evidence.
- Critical deterministic workflows and policy denials must pass 100%; track flakiness, quarantine only with an owner and expiry, and never skip a critical release gate. Exploratory model-dependent evals use synthetic content, budgets, pinned prompts/tool schemas and model identifiers; score using observed outcomes and invariant checks rather than an LLM’s self-assessment. Run outside fork PRs; publish redacted summaries. Deterministic fake-client evals remain required.
- Exclude generated files with an explicit report, not hard-to-test policy. Change thresholds only by a documented review. Gather macOS coverage with Xcode tooling; portable reports use SwiftPM/LLVM. Keep platform UI acceptance scenario-based.
- Every release includes an evidence matrix: OS/toolchain, artifact and fixture versions, checks run, results and known gaps; include minimum and current OS coverage.

## CI plan

[Browser CI](../../.github/workflows/feature-ci.yml) builds SightCore, checks formatting and runs tests in Swift 6.2.3 on Linux, enforcing total and changed executable line coverage from LLVM LCOV. The Apple silicon `macos-15` job uses Xcode 16.4 to build the unsigned app and run unit and UI tests against loopback fixtures. See the [desktop test and profiling guide](feature-1-session.md) for local commands and coverage limits. Split minimum-OS and signed-entitlement verification into explicit pre-release evidence when hosted runners do not provide that environment. Use macOS sessions for interactive checks. Nightly long-run, compatibility and persona suites remain planned. Never expose deployment secrets to fork PRs or untrusted code; sign only reviewed release refs in protected jobs. Protect main with required checks and review.

The macOS job checks that Xcode and SightCore pin the same packages before using the [native build wrapper](../../tools/xcodebuild-sight). On arm64 macOS 27.2.1 with Xcode 27.2, a fresh resolve with an empty package cache and `-disablePackageRepositoryCache` fetched ZIPFoundation 0.9.20, swift-asn1 1.7.5 and swift-crypto 3.15.1 at their committed revisions. A second resolve and an unsigned Debug build passed using the same checkouts with `GIT_ALLOW_PROTOCOL=file`. A synthetic credential request also verified that Git left a configured helper and askpass program unused. [Local build instructions](feature-1-session.md#macos)

## macOS app icon

The three Pixelmator layer exports recombined within one 8-bit channel level of the full 1024-pixel artwork at every pixel. Icon Composer rendered the default, dark and both tinted appearances. The default icon was also inspected at 32 points. On macOS 27.2.1 the built app returned the Sight artwork through NSWorkspace’s file-icon API. The compiled catalog contained Aqua, Dark Aqua and Tintable stacks, and a separate Release build exercising the legacy resource selection packaged the ten-size ICNS with the correct Info.plist key. Actual Xcode 16.4 and macOS 15.4 execution remain open. [Source and fallback regeneration](release.md#macos-app-icon).

## Feature 1 regression evidence

- `BrowserControllerTests.testReloadDoesNotSubmitAnAddressDraftInAnEmptyTab` covers Reload with an unsubmitted address on a blank tab. The original behavior realized a WebKit view and sent the address. Native verification on macOS 26.6.2 (25G83) exercises Cmd-R and the Reload button with an unsubmitted draft.
- `BrowserJourneyTests.testKeyboardTabsAndRecoveryAfterWindowCloseForcedExitAndQuit` checks the selected address and order after each relaunch, including a separate clean Cmd-Q cycle.
- `BrowserControllerTests` covers same-document URL persistence, identical-URL history before a new link, fragment Back during loading, and WebKit's directional Back behavior for history added without a gesture. The slow history fixture checks that Stop keeps the committed session URL and that retry preserves Forward.
- `BrowserControllerTests.testReloadAfterStoppingACompletedFragmentTraversalWithDuplicateEntries` checks that Back reaches the most recent duplicate fragment while an iframe is loading. Stop followed by Reload must replace the document, keep the selected history entry and preserve Forward.

## External web links

The native integration tests send multiple links before restore, check their committed order and count live WebKit pages. They also check named-profile storage, private history exclusion, blank-tab reuse and rejected URLs. On the host Mac, a targeted LaunchServices cold open produced one tab in a fresh session. A warm open used the same process. Reopening a saved two-tab session with a third link left the previous page dormant. A named profile recorded its own link and a private link stayed out of the library and both session snapshots after quit.

The standalone arm64 Release build launched in a disposable macOS 26.6.2 guest. HTTP and HTTPS initially resolved to Safari. Choosing **Keep Safari** in the system prompt preserved both associations. Choosing **Use Sight** on a subsequent request assigned both to Sight with one confirmation. A separate app opened loopback links with Sight stopped, running and in a selected private tab. A guest-only TLS fixture received the HTTPS request, and Sight showed the expected title and committed HTTPS origin. The fixture trust was removed afterward. The host account kept its existing default browser. Exact macOS 15.4 remains unqualified.

## Feature 2 regression evidence

- `testSidebarResizesWithPointerAndKeyboardAndRestores` drags the native splitter to its lower bound, checks that Space, group and tab controls remain accessible, widens the rail with an arrow key, relaunches, and double-clicks to reset. `testSidebarBoundsProtectPageWidthAndPreservePreferredWidth` checks the 640-point window limit and the 440-point maximum.
- `dropsRotateOnlySiblingSlotsAndPersistTheResult` covers long moves in both directions, nested groups, identity, archive round trips and rejected drops. A native controller regression rejects an out-of-date profile or Space even when both row IDs match. The UI journey drags tabs and nested sibling groups, attempts a drop across sections and checks the regular workspace after relaunch.
- `WorkspaceTests` covers v1 migration and recovery, round-trip offline interchange, per-Space selection, close/undo, pin-home preservation, private-tab exclusion, and rejection of invalid group and Space references. Tab reordering swaps only neighboring rows in the same sidebar section, including when the saved positions are interleaved.
- `BrowserControllerTests` checks lazy restore across Spaces, closing a pin without deleting it, and protecting the current session when import cannot be saved. `BrowserJourneyTests` checks keyboard Space switching and pin-home navigation after relaunch. The [exit issue](https://github.com/Shreyasdbz/sight-browser/issues/20) tracks interactive visual, keyboard, and VoiceOver checks.
- Workspace decoding rejects open and recently closed tab URLs disallowed by the navigation policy in both v1 and v2 archives.
- `BrowserJourneyTests.testRestoreAndNextTabRevealSelectedPinsInNestedGroups` checks nested pin visibility and indentation on restore, the tab action menu's explicit name, and that Next Tab reveals a sibling pin after its ancestor is collapsed. The [native verification report](feature-2-spaces.md) records the keyboard and VoiceOver passes, real workspace dialogs, interrupted-write recovery, and the five-Space launch and memory sample.

## Feature 3 regression evidence

- Profile and private-store tests cover WebKit cookie isolation, resetting the ephemeral store when the last private tab closes, and case-specific workspace restore. The private-tab UI journey checks the visible mode indicator and regular-only restore. SightCore tests exclude private tabs from undo, snapshots, and export.
- The regular-profile browsing library has portable tests for ordering, removal, history bounds and corrupt-file preservation. Native tests use the fixture page to check history and explicit bookmarks, private exclusion, WebKit find results, and zoom/reset.
- Permission tests verify origin normalization and require a selected, committed main-frame origin both before and after asynchronous media consent. Download tests exercise a WebKit transfer from a cookie-authenticated attachment, duplicate destinations, picker cancellation, a failed destination, and private transfer teardown.
- Review regressions cover recovery after a library write error, preserving history deletions over passive tab restoration, WebKit blob/data download links, and revoking media consent without losing Back/Forward navigation.
- Repeated authenticated attachment clicks stay on the source page without a page-load error. Save, duplicate destination, cancellation, and write failures report their outcome through Downloads.
- A delayed attachment response in a background tab clears the tab's loading state without starting a download or replacing the committed page.

## Feature 4 regression coverage

- SightCore tests canonicalize the seven documented Store listing IDs and reject lookalike domains, credentials, nonstandard paths, and malformed IDs. Synthetic CRX3 fixtures exercise RSA and ECDSA verification, archive tampering, signer/ID mismatch, malformed envelopes, and rejection of unsafe archive paths and links.
- `verifiedCRXRequiresPinnedPublisherForLegacyDeveloperKeys` checks that a legacy RSA developer proof needs a valid pinned ECDSA publisher proof. It rejects absent, unpinned and corrupted publisher proofs. Grammarly's live package exposed this compatibility case.
- The arm64 Xcode build exercises the CryptoKit path for CRX3 SHA-256 and ECDSA, while the Linux job uses the corresponding Swift Crypto APIs. Both paths use Swift Crypto's RSA implementation.
- `testChromeStoreRequestUsesCurrentPackageSelectionVersion` checks the CRX3 request, including the package-selection version and Sight user agent. The live Store returned HTTP 204 for both password managers under the previous version.
- A native XCTest uses a first-party MV3 fixture to check default denial, explicit site grants, revocation on fresh navigation, unload, and exclusion from unconfigured profiles and private tabs. Its native run and the vendor matrix are tracked in the [Feature 4 verification guide](feature-4-extensions.md).
- A native XCTest for the production manager covers review cancellation and approval, default host denial, enable/disable/remove, and profile-local unpacked installs. The native tests and interactive management UI have not been verified on Linux.
- Review regressions cover exact scheme and host grants, a Store response with no available package, Unicode listing slugs, tab identity across Spaces, pin-home activation, and profile-local extension tab and options requests.
- Extension options fixtures cover WebKit tab URL/title metadata, close/reopen, failed startup load and disable without losing saved addresses, and cleanup on uninstall. The background tab check awaits the JavaScript `tabs.create` result before asserting profile, selection, and tab count. Only a loaded extension in the same profile can open a saved page. Portable archive tests cover rejection, uninstall cleanup in primary and recovery snapshots, and private exclusion.
- Workspace interchange tests verify that exports and imports omit profile-bound extension URLs: open slots become blank, closed extension entries are dropped, and local snapshots retain both.
- `testSafariCompatibleUserAgentMatchesAcrossPagesPopupAndWorker` reads the Safari-compatible user agent from a regular page, a private page, a first-party extension popup and its service worker. It checks that the regular page and popup use the named profile's data store and that the private page has no WebExtension controller.
- Verified-update SightCore fixtures cover full signing-key pins, matching manifest backfill, numeric version ordering, and permission and host additions. A macOS regression uses signed synthetic packages to exercise cancellation, an interrupted check, failed activation commit, restart cleanup, profile isolation, and one-package rollback without restoring removed capabilities. See the [native verification checklist](feature-4-extensions.md#verified-update-checks).
- `contentScriptReviewTracksFiltersFramesAndWhichScriptRuns` checks that review identifies removed match exclusions and globs, changes to frame and execution settings, and the specific script affected on a shared origin. Reordering script declarations preserves the review result.
- `testExtensionRollbackRetainsOnlyWholeSiteGrantsAuthorizedByBothPackages` uses two packages with the same `version_name` and legacy install metadata. It checks their distinct numeric versions across restore and rollback.
- On macOS 27.2.1, `testExtensionRollbackRetainsOnlyWholeSiteGrantsAuthorizedByBothPackages` verifies that a saved path-limited grant produces no WebKit access. Replacement keeps an explicitly approved whole host shared by both packages and drops narrowed, widened, disjoint and removed grants, including when the extension declares `activeTab`. See the [updater evidence](feature-4-extensions.md#verified-update-checks).

## Local address suggestions

Typing in the address field queries at most 1,000 committed history entries from the active regular profile and shows up to five results. A URL or host prefix takes precedence over a title prefix. Recency orders ties. Press the arrow keys to choose a result, Return to navigate or Escape to dismiss. Typing alone never calls the navigation handler. Private tabs and profiles with no matching history show no suggestions.

The portable regression covers ranking, case folding, scheme and www prefixes, result limits and deletion. The native journey seeds a synthetic history file and checks the fixture’s request counter before and after Return. It also exercises pointer activation, Escape, private tabs and a second profile. A separate native run on arm64 macOS 27.2.1 highlighted the second of two results with zero fixture requests, then observed exactly one request for that result after Return. Keypad Enter selected the first result in another run. With no highlight, Return loaded the typed address. The tab-switch chord continued to work while matches were open. Spoken VoiceOver output and IME behavior were outside the native run.

## Command palette

On macOS 27.2.1 (Apple M5 Pro, 48 GB), a focused loopback page installed its own Cmd+K handler. With the default setting, Cmd+K opened Sight’s palette and the page received zero events. After adding its origin in Settings, the page received one event and the palette stayed closed. On a different origin and again after removing the exception, Sight opened the palette and the page count stayed at zero. Arrow keys and Return opened the second of two matching bookmarks. Escape returned focus to the original webpage button. Cmd+L moved directly from the palette to the address field. A phrase unique to the body of a loaded page found its tab. The regular bookmark was absent in private mode. Saving to Reading List and opening that list showed the committed address.

The Debug workspace held 1,003 tabs across 11 Spaces and 10,000 bookmarks. With the palette open, the native driver alternated one key after a common prefix. Each press introduced a unique bookmark result near the end of the library. Timing ran from posting the key event to observing the matching native accessibility button. After two warmups, 40 samples gave **24.3 ms median, 27.8 ms p95 and 30.1 ms maximum**. The fixture received zero requests for dormant pages. These timings exclude opening and indexing the workspace.

The [portable release benchmark](../../testing/palette-search/main.swift) measures indexing and filtering separately. With 500 tabs and 10,000 bookmarks, indexing took 18.1 ms and 90 filter queries took 2.7 ms at p95. With 100,000 bookmarks the same run took 193 ms to index and 14.6 ms at p95 to filter. Both runs returned 640 matches in total.

On arm64 macOS 26.6.2, VoiceOver announced the focused search field. Down, Down and Up announced Add Bookmark, Add to Reading List and Add Bookmark respectively. Escape returned to the fixture’s web content. The two new XCUITest journeys compiled. Their keyboard workflows were verified independently with native input and Accessibility.

Native regressions cover same-URL reload during text extraction, HTML error documents, hidden and editable text, private isolation, profile switches, action persistence, dormant tab selection metadata and Return during a result reorder or removal. Core fixtures cover ranking, Unicode and old library files without a Reading List field. Exact macOS 15.4 remains open under #16.

## Window layouts

On arm64 macOS 27.2.1, Horizontal, Vertical Tabs and Full Vertical retained a selected live page with unsaved form input. At the 640-point window minimum, Full Vertical kept a 222-point rail and a 409-point page. A bookmark opened the expected loopback page. Its visibility, the section disclosure, rail preference, layout and selected tab survived relaunch. Moving the pointer three points inside the window’s left edge revealed the rail. Moving back over the page hid it. Cmd+B pinned and unpinned the rail. A private window with the rail hidden showed Private and the committed origin in its title. The address overlay repeated both. Revealing the rail exposed neither a regular bookmark nor the extension-management action. The private fixture URL was absent from the saved profile files.

Switching layouts mid-edit kept the draft and its caret at offset 28. The native overlay accepted a seven-character suffix at that position. Escape returned focus to the original web area, with a byte-identical fixture request log. The compact address and Cmd+L both accepted immediate typing. Return navigated the selected tab. The extension action regression holds the anchor through actual WebKit popover presentation and releases it on close.

On arm64 macOS 26.6.2, VoiceOver’s live caption panel identified all three layout choices and the native menu checkmark on the selected one. It announced Reveal Tab Rail, moved to Hide Tab Rail after activation, and identified the native address editor from the hidden rail, including the selected URL. Typing replaced the selected URL. Escape returned focus to the original fixture’s web content. These checks used a disposable guest with VoiceOver enabled. Exact macOS 15.4 remains tracked under #16.

## Article Reader

On arm64 macOS 27.2.1, Cmd+Shift+R opened the fixture article and kept its original address and HTTP origin visible. Closing Reader restored the unsaved form value and the page’s measured scroll position of 1,190 pixels. Following a Reader link navigated the original tab, and Back returned to the article. A directory page remained visible with unavailable feedback. The private article address was absent from both saved session snapshots and library history after quit. In a separate fresh navigation, the fixture server recorded seven initial requests. Its log was byte-identical before opening Reader, after the reading surface rendered and after returning to the original page.

Native WebKit regressions check article headings, prose, relative links, image-link descriptions, script and form exclusion, and rejection of teaser indexes and whitespace-only prose. They exercise independent zoom, transient data stores, source navigation, and recovery when the reading view reports process termination. The keyboard journey is also recorded in the UI suite. Minimum-OS and spoken VoiceOver qualification remain open.

## Bookmark HTML import

Portable fixtures cover duplicate URLs, Unicode, repeated folder names across branches, an address saved while the preview is open, manual re-saving, and undo after archive decoding. Native parser fixtures cover Safari’s top-level entries, Chrome-style nested lists, incomplete HTML, glossary rejection and exclusion of description links. A native disk failure on import and on undo preserves the last committed state. Retrying each operation succeeds.

On arm64 macOS 27.2.1 the native file picker opened a synthetic export with two new bookmarks, two duplicates and two skipped entries. Cancelling preserved the single existing bookmark. Confirming retained its title and folder and added both Unicode entries. After relaunch, undo removed exactly those two additions and cleared the persisted receipt. A separate keyboard run opened Bookmarks with Cmd+Shift+B and the file picker with Cmd+Shift+I. Return confirmed the preview. With the bookmarks list focused, Cmd+Z undid the import both immediately and after a fresh launch.

## Address clipboard

On arm64 macOS 27.2.1, the native keyboard and Browser menu checks used a disposable session, a named pasteboard and loopback pages. Copy Address wrote the selected page to both text and URL representations and left an unsubmitted draft in place. Copy Clean Link removed the campaign tag and preserved the encoded field and fragment. A file URL produced a visible error with zero new requests. Pasting a URL alongside whitespace text followed a redirect, released address-field focus and copied the final URL. Copying and cleaning a private page selected its own address. Closing it restored the regular page as the copy source.

The portable fixtures check signed links, query byte preservation, site-specific fields, semicolons and supported schemes. Native controller tests also exercise blank tabs, unsupported clipboard types and private history exclusion. The checked-in UI journey covers the shortcuts and menu using a named pasteboard. XCUITest authorization was unavailable for this verification, so the native journey above used process-targeted input and Accessibility. Cross-device clipboard behavior and macOS 15.4 were outside this run.

## Page printing

Cmd+P opens the system print sheet for the current committed page. On arm64 macOS 27.2.1, a fixture with a CSS page break produced two PDF pages in both a regular and a private tab. PDFKit checked the selected document’s heading and text on both pages. The keyboard UI journey opened and cancelled the system sheet in each tab. A separate native Save as PDF run wrote a 20,321-byte, two-page document. PDFKit found the expected heading and body on each page. Cancelling a second save after entering a different filename left that destination absent. The private job uses a generic title and the private fixture stayed out of Sight history. Physical printer output and macOS 15.4 are outside this run.

## Optional engine qualification

The [Chromium trial](../research/chromium.md) records arm64 upstream-client results and repeat commands. The loopback check covers link navigation, an explicit renderer failure and reload, and regular/private cookie and local storage isolation. It disposes two successive private contexts and verifies that each context and its targets disappear from Chromium’s live lists. Repeat the same checks against the native Sight host before offering engine switching.

The [install-time consent trial](../research/chromium.md#withholding-access-during-installation) uses same-key signed fixture versions, an install worker and independently visible page markers. Exercise install on already-open sites, fresh navigation, explicit grant, revocation, replacement and renderer recovery. Keep private and second-profile controls open alongside a granted regular page. Repeat on each proposed engine revision because upstream defaults and installer eligibility can change.

The [Sight-owned CEF host matrix](../research/chromium.md#sight-owned-grant-enforcement) adds same-host HTTP and HTTPS controls, signed replacement under broad user settings, grant revocation, and a CEF-created private context. Its extension-disabled case checks page markers, extension page availability and the running worker. Native policy test results and production policy qualification are tracked separately in #52.
