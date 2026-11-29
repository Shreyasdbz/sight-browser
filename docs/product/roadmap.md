# Core-out roadmap

Do not start a new feature epic until the prior one meets its exit gate. Schedule isolated feasibility spikes for irreversible decisions; a spike is not feature work or proof of shipping. Every epic includes regression fixtures, sufficient telemetry-free local diagnostics, keyboard/accessibility assessment, and an update to the status/known-limits docs.

| Order | Feature epic | Done means |
| --- | --- | --- |
| 0 | [Foundations and developer loop — prerequisite milestone](https://github.com/Shreyasdbz/sight-browser/milestone/1) | Runnable unsigned `apps/macos` debug target in Apple silicon CI, `packages/sight-core` tests on Linux, and navigation/security baseline decisions. Resolve WebKit/extension distribution feasibility before public compatibility commitments. |
| 1 | [Navigation and durable local tabs (#3)](https://github.com/Shreyasdbz/sight-browser/issues/3) | Real WKWebView against fixture origins; accurate URL/error state, keyboard and focus, open/switch/reorder/close/undo; crash-safe restart across normal close, quit and forced exit; measurable startup and resource budget. See the tasks below. |
| 2 | [Spaces, pins and pinned groups (#9)](https://github.com/Shreyasdbz/sight-browser/issues/9) | Create/rename/reorder/move with stable identity, group hierarchy and correct pin-home behavior; no deletion on hibernation or window close; keyboard and VoiceOver; versioned export/import round trip complete. |
| 3 | [Daily-driver fundamentals (#10)](https://github.com/Shreyasdbz/sight-browser/issues/10) | Data-store/profile and private isolation, browser permissions, downloads, local history/bookmarks, find/zoom and critical utility. Pass site/file/permission fixture matrix and document constraints on passkeys, media and DRM. |
| 4 | [Chrome extensions (#11)](https://github.com/Shreyasdbz/sight-browser/issues/11) | Demonstrate the [launch workflows](../adr/0003-extensions.md#must-have-launch-extensions) for 1Password, Bitwarden, uBlock Origin Lite, Dark Reader, Grammarly, React Developer Tools and Redux DevTools through built-in Store install, plus the Apple Passwords pairing and fill gate in [#39](https://github.com/Shreyasdbz/sight-browser/issues/39). Check permissions and lifecycle on macOS 15.4 and current supported macOS; publish the compatibility matrix and escalate blockers. No sideload-only fallback presented as done. The manual updater and its native evidence are tracked in [#34](https://github.com/Shreyasdbz/sight-browser/issues/34). |
| 4a–4d | [Desktop layouts, command palette and cleanup](#desktop-layout-search-and-cleanup) | Deliver the four desktop outcomes below in order. Qualify each on the Mac before opening the next. Continuity follows these local workflows. |
| 5 | [Continuity (#12)](https://github.com/Shreyasdbz/sight-browser/issues/12) | Automatic profile, Space, pin and bookmark sync through iCloud Drive or a chosen folder. Prove offline merge, deletion, migration and two-device recovery with different open tabs. [Workspace folder ADR](../adr/0010-workspace-folder.md). |
| 6 | [MCP and opt-in assistant (#13)](https://github.com/Shreyasdbz/sight-browser/issues/13) | Local read-only scoped developer tools, explicit trust boundaries and no private/credential leakage; run deterministic safety and valued-use evals. Add user-visible context approval before provider requests; no action mode until reviewed. |
| 7 | [Polished release (#14)](https://github.com/Shreyasdbz/sight-browser/issues/14) | Clean machine install and verified update/rollback on Apple silicon, documented OS compatibility, account-free export, and no known data-loss, isolation or signing blockers. Stage the marketing site independently of native folder sync. |

After the current browser parity goal, automate Chromium security update detection, qualification and signed delivery. Railway is a candidate for the watcher. [Post-parity security updates](https://github.com/Shreyasdbz/sight-browser/issues/118)

## Parity checkpoint

As of November 29, 2026, the WebKit shell supports the three tab layouts, page-only Zen, private sessions, multiwindow restore, cross-window tab search, and local Markdown with offline Mermaid rendering. Native folder-sync tests cover conflicts and interrupted exchanges. The Chromium host remains a development build with user extensions disabled. [Local documents](../engineering/local-markdown.md) · [Native evidence](../engineering/quality.md) · [Engine qualification](../research/chromium.md)

| Workflow | Remaining evidence or dependency |
| --- | --- |
| Extensions | [Per-site grants](https://github.com/Shreyasdbz/sight-browser/issues/52) need a production policy that also excludes private contexts. [Apple Passwords](https://github.com/Shreyasdbz/sight-browser/issues/39) needs supported vendor pairing. [React and Redux panels](https://github.com/Shreyasdbz/sight-browser/issues/36) must inspect the real fixture in Sight. The [extension release gate](https://github.com/Shreyasdbz/sight-browser/issues/11) stays open. |
| Chromium browsing | The [engine picker](https://github.com/Shreyasdbz/sight-browser/issues/41) depends on qualification. Remaining checks include [scrolling to an offscreen Find match](https://github.com/Shreyasdbz/sight-browser/issues/105), [session-only download records](https://github.com/Shreyasdbz/sight-browser/issues/102), and [signed Keychain continuity](https://github.com/Shreyasdbz/sight-browser/issues/97). |
| Audio and privacy | [Audible tabs](https://github.com/Shreyasdbz/sight-browser/issues/59) still need qualified output controls and accessibility evidence. The [Chromium audio indicator](https://github.com/Shreyasdbz/sight-browser/issues/167) needs a tab-scoped signal that preserves private isolation. [Private tracker exceptions](https://github.com/Shreyasdbz/sight-browser/issues/87) must protect the outgoing page and correctly handle the incoming page’s first request. |
| Files and workspace | The [archive reader](https://github.com/Shreyasdbz/sight-browser/issues/92) still needs a signed Finder launch with quarantine intact and minimum-OS evidence. [Workspace continuity](https://github.com/Shreyasdbz/sight-browser/issues/12) needs a [two-Mac signed iCloud Drive exchange](https://github.com/Shreyasdbz/sight-browser/issues/107) with independent open tabs. |
| Hardware and release | [Camera and microphone](https://github.com/Shreyasdbz/sight-browser/issues/28) need physical permission and revocation checks. [Minimum macOS and performance](https://github.com/Shreyasdbz/sight-browser/issues/16) need the 15.4 journeys and dedicated-Mac measurements. The [release gate](https://github.com/Shreyasdbz/sight-browser/issues/14) covers signed distribution, update and rollback. |
| Later work | [Permissioned local MCP and assistant tools](https://github.com/Shreyasdbz/sight-browser/issues/13) follow the earlier feature gates. [Automated Chromium security delivery](https://github.com/Shreyasdbz/sight-browser/issues/118) follows browser parity. Railway remains a candidate for the upstream watcher. |

GitHub declined to start both hosted Browser CI jobs for the November 29 checkpoint, citing billing or the account spending limit. The local macOS and Linux runs are recorded separately. [Hosted CI recovery and acceptance criteria](https://github.com/Shreyasdbz/sight-browser/issues/195)

### Daily workflow priorities

Use Arc for interaction, motion and copy, Search for lightweight WebKit workflows, and Orbit for vertical browsing and shortcuts. Search and Orbit’s features below are drawn from their published source and documentation. Use the existing [native quality checks](../engineering/quality.md) to verify Sight’s implementation.

| Order | Workflow | First acceptance check |
| --- | --- | --- |
| 1 | Full Vertical and Zen | Finish [the page inset](https://github.com/Shreyasdbz/sight-browser/issues/197). Fix the existing Zen overlap before tuning rail materials and group motion. |
| 2 | Peek | Open a linked page temporarily, dismiss with Escape, or open it as a normal tab. The original page keeps its scroll position and form contents, and receives focus again on dismissal. Cover keyboard access and profile/private isolation. [Orbit](https://github.com/emilnator/orbit/blob/77cabd65fe6d3577389350f7aff5e4d75633a937/README.md#what-it-does) |
| 3 | Reader | Review a local article fixture for readable text at narrow widths and preserved page position when exiting Reader. [Search](https://github.com/driceroland/Search/blob/1092824b57e18382776b3ab73504f9b5c87d4156/README.md#what-it-does) |
| 4 | Video | Qualify the existing Float Video action before testing automatic float for a site where the user has already used the command. Moving between tabs must leave calls and other media alone. [Orbit](https://github.com/emilnator/orbit/blob/77cabd65fe6d3577389350f7aff5e4d75633a937/README.md#what-it-does) |
| 5 | External links by Space | Start with opt-in exact-host rules for links received from another app. Verify cold launch, an already open window, and safe fallback after a Space is deleted. Keep routing within the chosen profile. [Orbit’s route test](https://github.com/emilnator/orbit/blob/77cabd65fe6d3577389350f7aff5e4d75633a937/scripts/smoke_test.py#L1756) |

Portable core qualification and release preparation can proceed alongside design research. The [Windows smoke test](../research/platform.md#windows-core-qualification), [signed desktop release](../engineering/release.md#desktop), and [Railway site](../engineering/release.md#railway) each have their own evidence.

## GitHub Project: Feature 1

Epic: [**Navigate and recover a local desktop session (#3)**](https://github.com/Shreyasdbz/sight-browser/issues/3). Scenario: on an offline-capable Mac, open local fixtures in a couple of tabs, work keyboard-first, close one, quit or crash, and return with order, selected tab and retained work intact. Dependencies: Foundation CI and WebKit minimum OS gate; no extensions, sync, AI, profile UI or mobile UI implementation.

| Sub-issue | Acceptance evidence |
| --- | --- |
| [Native window and WebKit navigation boundary (#4)](https://github.com/Shreyasdbz/sight-browser/issues/4) | Fixture HTTPS and local navigation, redirects, popup/external scheme policy, truthful origin, errors and back/forward/reload/stop; renderer crash doesn’t crash shell. |
| [Address field and keyboard-first tabs (#5)](https://github.com/Shreyasdbz/sight-browser/issues/5) | Valid URL vs search rules, no keystrokes sent before commit by default, switching/reorder/undo and focus transitions tested with keyboard, IME and VoiceOver. |
| [Portable tab model and atomic session store (#6)](https://github.com/Shreyasdbz/sight-browser/issues/6) | Stable tab IDs, order and selection; restart after quit/window close, forced exit and corrupt snapshot recovery; migration fixture and private state exclusion. |
| [Lazy restore and performance baselines (#7)](https://github.com/Shreyasdbz/sight-browser/issues/7) | No web view for dormant tabs before needed; record startup and first navigation, 1/20/100-tab footprint and background CPU on reference Mac; publish methodology and enforce agreed budgets. |
| [Feature 1 exit verification (#8)](https://github.com/Shreyasdbz/sight-browser/issues/8) | macOS UI fixture workflows plus heavy-tab and keyboard personas; no flaky critical path or open data-loss defect. Manual VoiceOver and clean state restore report on minimum and current supported systems. |

On the [GitHub Project](https://github.com/users/Shreyasdbz/projects/9), use the repository Milestone to identify the roadmap feature. Priority reflects sequencing: P0 for the current feature, P1 for the next core epics, and P2 for later epics; all are still release gates where specified above. Keep one issue per independently verifiable outcome: parent epic, owner, dependency, one paragraph of scope, checklist of acceptance evidence, and link here. Move from Todo to In Progress when work starts and to Done only when the gate is met; record blockers or review links in the issue. Split later epics into tasks only once the prior gate is close.

## GitHub Project: Feature 2

Epic: [**Spaces, pins and pinned groups (#9)**](https://github.com/Shreyasdbz/sight-browser/issues/9). Organize work locally without accounts. A Space is not a privacy boundary. Switching Spaces keeps each Space’s own selection and does not discard any metadata.

| Sub-issue | Acceptance evidence |
| --- | --- |
| [Portable workspace model (#17)](https://github.com/Shreyasdbz/sight-browser/issues/17) | Ordered named Spaces and nested pinned groups; stable tab identities; independent selections; pin home stays fixed across navigation; safe moves, close, and undo. |
| [Migration and workspace interchange (#18)](https://github.com/Shreyasdbz/sight-browser/issues/18) | Convert v1 into a single default Space without losing tab IDs, order, selection, or close history. Atomic snapshots and export/import share the validated v2 format and exclude private tabs. |
| [Native sidebar (#19)](https://github.com/Shreyasdbz/sight-browser/issues/19) | Switch Spaces, manage pins and folders, and move items with labeled native controls and keyboard commands. Explicit Go to Pin Home and Unpin actions; closing a pin leaves its home in the sidebar. |
| [Feature 2 exit verification (#20)](https://github.com/Shreyasdbz/sight-browser/issues/20) | Clean-profile keyboard and VoiceOver journeys, visually reviewed sidebar, post-quit/forced-exit restore, and export/import round trip. |

Imports are explicit replacements after confirmation, not a merge. A workspace file contains browsing metadata and must be treated as sensitive. No sync, profile isolation, mobile UI, or new page privileges are included. See the [native verification report](../engineering/feature-2-spaces.md). Exact macOS 15.4 verification for Features 1–2 and physical-Mac performance budgets are tracked in [#16](https://github.com/Shreyasdbz/sight-browser/issues/16); [sidebar resizing (#22)](https://github.com/Shreyasdbz/sight-browser/issues/22) and [drag-and-drop reordering (#23)](https://github.com/Shreyasdbz/sight-browser/issues/23) are follow-ups.

## GitHub Project: Feature 3

Epic: [**Daily-driver fundamentals (#10)**](https://github.com/Shreyasdbz/sight-browser/issues/10). Scenario: browse in two local profiles and a private context, manage site access and files explicitly, and return to regular browsing without leaking private activity into browser records. No extensions, sync, or mobile work.

| Sub-issue | Acceptance evidence |
| --- | --- |
| [Profiles and private browsing (#24)](https://github.com/Shreyasdbz/sight-browser/issues/24) | Persistent WebKit stores and workspaces are isolated by profile; private browsing uses an ephemeral store and is excluded from restore, export, undo, and history. Verify storage isolation, teardown, and relaunch. |
| [Site permissions (#25)](https://github.com/Shreyasdbz/sight-browser/issues/25) | Explicit current-origin consent for supported capabilities; reject ambiguous origins and verify allow, deny, revocation, OS denial, and navigation during the request. |
| [Native downloads (#26)](https://github.com/Shreyasdbz/sight-browser/issues/26) | User-selected destinations, safe names, progress and cancellation; fixture evidence for authenticated files, duplicates, failure paths, and no auto-open. |
| [History, bookmarks, find and zoom (#27)](https://github.com/Shreyasdbz/sight-browser/issues/27) | Local regular-profile history, explicit bookmarks and deletion, plus keyboard-accessible Find in Page and zoom. Verify durability, corruption handling, and private exclusion. |
| [Feature 3 hardware follow-up (#28)](https://github.com/Shreyasdbz/sight-browser/issues/28) | Verify real camera and microphone permission, capture, revocation, and re-prompt behavior on physical Apple silicon hardware. |

## GitHub Project: Feature 4

Epic: [**Chrome extensions (#11)**](https://github.com/Shreyasdbz/sight-browser/issues/11). The [extension ADR](../adr/0003-extensions.md) records the Store endpoint decision and must-have workflows. Neither first-party fixtures nor signature verification prove Store or vendor compatibility.

| Sub-issue | Acceptance evidence |
| --- | --- |
| [Store decision and verified package install (#30)](https://github.com/Shreyasdbz/sight-browser/issues/30) | User-initiated public endpoint fetch, signed identity, bounded staging and rejection fixtures. |
| [Runtime isolation and permission lifecycle (#31)](https://github.com/Shreyasdbz/sight-browser/issues/31) | Public WebKit integration and fixture evidence for default denial, scoped grants, profile isolation, private exclusion, and unload. |
| [Installation, management, and action UI (#32)](https://github.com/Shreyasdbz/sight-browser/issues/32) | User-initiated install and permission review, accessible controls, and required extension action/tab/window adapters. Depends on #30 and #31. |
| [Native compatibility evidence (#33)](https://github.com/Shreyasdbz/sight-browser/issues/33) | Compare all seven versioned workflows against Chrome on both supported macOS test targets; escalate gaps. Depends on #30–#32. |
| [Verified updates follow-up (#34)](https://github.com/Shreyasdbz/sight-browser/issues/34) | Manual Store check, same-key CRX3 and version validation, explicit review, and one profile-local rollback package. No background polling in Feature 4. Record native results independently of updater status. |

## Desktop layout, search and cleanup

The project director owns feature requests and can veto product direction. The delivery owner sets the working order, maintains the board, reviews and fixes pull requests, and merges them when their checks pass. The owner records outstanding release qualifications at each exit gate. Revisit the order when a user requirement changes or a platform trial invalidates an assumption.

**Current extension work.** The [manual updater](../engineering/feature-4-extensions.md#verified-update-checks) passed its live Dark Reader upgrade and rollback on macOS 27.2.1. Exact macOS 15.4 qualification remains open. The [CEF host trial](../research/chromium.md#withholding-access-during-installation) found an install-time withholding path and verified it through signed replacement. The [Sight-owned CEF host](../research/chromium.md#sight-owned-grant-enforcement) enforced one HTTP site through install, signed replacement and settings using Chromium’s test policy provider. [Production enforcement](https://github.com/Shreyasdbz/sight-browser/issues/52) requires a supported profile policy source and unconditional private exclusion. Keep CEF extensions disabled and defer maintaining a Chromium fork. [Apple Passwords pairing](https://github.com/Shreyasdbz/sight-browser/issues/39) remains the current extension priority. The [engine selector](https://github.com/Shreyasdbz/sight-browser/issues/41) follows native host, isolation and distribution qualification. Built-in private browsing opens with **Cmd+Shift+N**. Keep [Feature 3’s private-tab checks](../engineering/feature-3-daily-driver.md#apple-silicon-verification) as regression gates.

The WebKit shell defaults to mixed layout, with a tab rail and a visible address field. The three layouts, command palette, disk and memory tools, and sharing to Notes or Reminders through the macOS picker are implemented. The issues below retain their acceptance evidence. Chromium engine choice and extension activation have separate release gates.

| Outcome | User workflow |
| --- | --- |
| [Three layouts](https://github.com/Shreyasdbz/sight-browser/issues/42) | Horizontal puts tabs, address and bookmarks at the top. Mixed keeps address and bookmarks at the top with tabs on the left. Full vertical puts back, home and a compact address at the top of the rail. Clicking the address or pressing Cmd+L opens an address overlay. Bookmarks collapse in the rail. Cmd+Shift+D toggles bookmarks and Cmd+B toggles rail auto-hide. Keyboard users can reveal the hidden rail and return focus to the page. |
| [Command palette](https://github.com/Shreyasdbz/sight-browser/issues/43) | Cmd+K searches local tab titles, sites, eligible content and bookmarks, runs bookmark and Reading List actions, and accepts the same address/search input as Cmd+L. Cmd+L remains address-only. A per-site exception passes Cmd+K through to that site. Measure typing latency on a large synthetic workspace and verify private exclusion from persistent indexes. [Reminders and Notes](https://github.com/Shreyasdbz/sight-browser/issues/44) are optional follow-ups. |
| [Disk cleanup](https://github.com/Shreyasdbz/sight-browser/issues/45) | Chart disk use by site and category with equivalent accessible text. Preview the selected data, explain sign-out effects, confirm deletion and remeasure. Verify other profiles and unselected records survive. |
| [Memory cleanup](https://github.com/Shreyasdbz/sight-browser/issues/46) | Show measured memory and attribution limits. Let users release selected inactive tabs while preserving their place. Explain state loss before acting, protect active work, and verify reopening and measured reclamation. |

### Full-vertical rail reference

![Director-supplied layout reference showing the rail beside an inset article](full-vertical-reference.jpg)

Use the director’s reference for the proportions and hierarchy of the full-vertical layout. The page fills an inset rounded surface beside a quiet neutral rail. A compact navigation row sits at the top, followed by the address field and new-tab button. Show the current Space’s root pins as favicon tiles, ordinary tabs as single-line rows, and pin groups as collapsible, subtly tinted lists. Anchor the Space switcher and library/settings controls at the foot. Keep the selected row legible in light, dark and increased-contrast appearances. At narrow widths, preserve the committed origin, keyboard access and room for the page. With full-vertical auto-hide enabled, the page extends to every window edge. Native traffic lights overlay its upper-left corner. The hidden rail, its origin field and its controls return on reveal. [Zen mode](https://github.com/Shreyasdbz/sight-browser/issues/113). Horizontal and mixed layouts remain selectable. [Rail implementation and visual checks](https://github.com/Shreyasdbz/sight-browser/issues/108)

The [Full Vertical inset change](https://github.com/Shreyasdbz/sight-browser/pull/198) brings the page up to the top of the window and aligns navigation with the top of the rail. The matched native comparison measures 58 points above the old page and 6 above the new one. Keep the keyboard, pointer, focus and width checks from that comparison for later rail polish. [Sight visual baseline](../engineering/full-vertical-macos.jpg)

At the 640-point minimum, the page-only Zen traffic lights overlap the top-left edge fixture's button and can minimize the window when the user clicks the upper part of that button. This reproduced before and after the Full Vertical inset change. For the Zen follow-up, test clicks across the whole button, preserve access to all three window controls, and check that keyboard reveal shows the committed origin and Escape returns focus to the page. Capture matched light and dark views and check Reduce Motion before tuning the rail material. [Observed in the Full Vertical comparison](https://github.com/Shreyasdbz/sight-browser/pull/198)

## Search browsing workflows

[Tracker protection (#87)](https://github.com/Shreyasdbz/sight-browser/issues/87) covers a bundled WebKit network list, per-profile controls and exact-host exceptions. Private browsing has a temporary switch shared by its tabs. A private site exception needs to pass both the destination’s first-request test and the outgoing document’s beacon test while keeping private hosts out of WebKit’s rule files. [Engineering decision and test instructions](../engineering/tracker-protection.md)

[Save Page As (#91)](https://github.com/Shreyasdbz/sight-browser/issues/91) exports the focused web page and the resources WebKit captured into one local web archive. Sight’s [offline reader (#92)](https://github.com/Shreyasdbz/sight-browser/issues/92) opens a saved file in a session-only tab. A reachable observer verifies that missing resources stay offline. The release qualification covers Finder delivery of quarantined archives. [File commands and supported content](../engineering/web-archives.md)

## Local documents

[Local Markdown and Mermaid (#77)](https://github.com/Shreyasdbz/sight-browser/issues/77) lets a reader open a file from Finder or Sight’s File menu. File access belongs to a session-only document tab. Related notes and raster images require explicit approval, and supported diagrams render offline with their source available. [File scope, renderer and update path](../engineering/local-markdown.md)
