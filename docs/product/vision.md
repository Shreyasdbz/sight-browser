# Product vision and scope

**Sight is a quiet Mac browser that remembers your workspace without making you depend on a service.** Arc is the primary reference for workspace organization, visual design, interaction, motion and interface copy. Search and Orbit inform workflow parity, and Dia informs how to ask about what is in front of you. Ordinary browsing must feel familiar before anyone learns Spaces, agent tools or customization.

Keep the page visually dominant inside a rounded inset surface. In Full Vertical, give the rail and floating controls a soft frosted treatment, use favicons for recognition, and give selection and expanded groups distinct, quiet treatments. Name actions with short, concrete verbs. Use brief motion to show where a surface came from or confirm an action. Typing and keyboard selection respond immediately.

The native desktop app targets macOS 15.4+ on Apple silicon. Keep new browser workflows and fixtures portable where their behavior can be shared. Linux runs the shared Swift suite today. Start Windows qualification with the same Swift suite, then measure what a native shell and engine can support on each platform. The later iPhone app should develop in lockstep with desktop once started, sharing workspace semantics, portable data and acceptance fixtures.

Sight’s desktop roadmap gives people a choice of layout, keyboard shortcuts and engine. The planned default pairs vertical tabs with a horizontal address bar. Switching among the three layouts should preserve the workspace, including tab order and selection. Extensions use documented, permissioned interfaces. The [desktop roadmap](roadmap.md#desktop-layout-search-and-cleanup) records the interaction details.

## Target feature set

Tiers describe intended scope, not what exists today. See [roadmap](roadmap.md) for working order.

| Tier | Area | Desktop target | iPhone parity intent |
| --- | --- | --- | --- |
| Core | Navigation | URL/search field, local suggestions, back/forward, reload/stop, progress, trusted origin display, context menus, conventional keyboard shortcuts, popups and external links. | Same navigation/search behavior; native touch, long-press, share sheet. |
| Core | Tabs | Vertical tabs as default, open/duplicate/reorder/move, recent tabs, undo close, windows and restore. Stable ordering, selected state, keyboard and VoiceOver operation. | Same tab and close/undo semantics; touch reorder, window differences where appropriate. |
| Core | Workspace | Spaces with stable IDs and obvious selection; pins and nested folders/pinned groups, stable home URL, close vs unpin, move across Spaces, bookmark/history search and export/import. | Same Spaces/pins/groups structure, ordering, undo and export format. |
| Core | Browser safety | Profile isolation and private windows; clear site data; TLS/error/permission UX; limits on popups and external protocol dispatch. No AI or account required. | Isolated data and explicit clear actions; OS-specific permission prompts. |
| Core | Everyday utility | Safe downloads, file selection, find-in-page, basic PDF/print, zoom, reader/system sharing, native accessibility and settings. | Downloads/share and accessibility; adapt print/zoom to OS. |
| Core | Compatibility | Built-in Chrome Web Store install of a documented MV3 subset, including the [must-have launch extensions](../adr/0003-extensions.md#must-have-launch-extensions); site grants, update/disable/uninstall and compatibility matrix. Evaluate passkeys, OS autofill, media, DRM and PiP before claims. | Keep permission semantics portable; verify supported extensions/password flows separately before promising parity. |
| Product minimum | Continuity | Automatically carry profile and Space organization, pins, bookmarks and portable settings in iCloud Drive or a chosen folder. Browse offline and restore open tabs on their originating device. See the [workspace data boundary](../adr/0010-workspace-folder.md). | Same workspace records and merge behavior. Each device owns its open tabs. |
| Product minimum | Developer control | Built-in local MCP opt-in for bounded inspection; page/console and Web Inspector as supported; test-fixture persona evals. Safe scoped actions only after policy review. | Same accept/revoke concept if feasible; no promise of background server or desktop dev tool equivalence. |
| Product minimum | User AI | Invoke on a selected page or tabs, preview what is sent, cite URLs, cancel; reversible saved workflows and local/bring-your-own-provider options evaluated later. | Same explicit context and consent; touch-first presentation. |
| Later | Power browsing | Split view, Peek, theming, user-configurable shortcuts, optional time/rules-based archiving, profile-specific settings, focused work modes. | Platform-specific UI; preserve workspace and data behaviors. |
| Later | Transfer and ecosystem | Arc/Chrome/Safari migration with preview and dry-run; browser-default/share integrations; broader extension coverage; optional signed agent connectors. | Same interchange format and semantics; separately qualify Apple default-browser entitlements and extensions. |

## SWOT

| Strengths | Weaknesses |
| --- | --- |
| A deliberately small shell on system WebKit; durable local workspaces; open contracts and opt-in agent tools. | System WebKit ties platform fixes to OS updates, extension/DRM parity is bounded, and macOS builds cannot be verified on Linux. Maintaining browser-grade UX takes time. |

| Opportunities | Threats |
| --- | --- |
| Arc migration demand; builders needing local, auditable browser context; a memorable smaller user experience rather than a feature-checklist clone. | Safari/Chrome defaults, Search and Orion already occupying the lightweight niche, extension distribution changes, security incidents, hosted cost, upstream churn and maintainer burnout. |

## Positioning and proof

- Initial audience: keyboard-heavy Mac users managing several work contexts; then developers using explicit browser tools. Validate with five task-oriented sessions, not a popularity survey. Start with “return to the workspace you left,” backed by a restart/export demo.
- Essential adoption proof: first clean session navigates without setup, import has a dry run and undo, and a published compatibility check precedes switching default browser. Offer a no-account trial; do not gate restore or export.
- Never market “uses less memory,” “supports your extension,” or “private AI” without workload, OS/version, site/extension or verified provider evidence respectively. Post measurement methods, current limitations, export format and maintenance status alongside releases.
- Keep local product free of required accounts or AI fees. If hosted services are offered free initially, cap costs transparently; a future paid tier funds optional services, never access to local browsing data.

## Decisions to close before launch commitments

| Decision | Input needed |
| --- | --- |
| Public release identity | Check name collisions, domain and bundle ID before investing in distribution assets. Do not copy competitor trademarks, artwork, or onboarding copy. [MPL-2.0 is settled](../adr/0008-license.md). |
| macOS release evidence | Validate macOS 15.4 and the current supported OS with arm64 builds; confirm the signing and distribution setup. |
| Chrome extension feasibility | Validate the Store distribution path and the [must-have workflows](../adr/0003-extensions.md#must-have-launch-extensions); document versions, gaps and blockers. |
| Hosted budget and mobile start | Set budget and workspace before Railway provisioning; choose a later mobile/Apple integration milestone. |
