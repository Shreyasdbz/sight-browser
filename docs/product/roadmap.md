# Core-out roadmap

Do not start a new feature epic until the prior one meets its exit gate. Schedule isolated feasibility spikes for irreversible decisions; a spike is not feature work or proof of shipping. Every epic includes regression fixtures, sufficient telemetry-free local diagnostics, keyboard/accessibility assessment, and an update to the status/known-limits docs.

| Order | Feature epic | Done means |
| --- | --- | --- |
| 0 | Foundations and developer loop | Runnable signedness-independent debug target in macOS CI, portable test package on Linux, and navigation/security baseline decisions. Resolve WebKit/extension distribution feasibility before public compatibility commitments. |
| 1 | Navigation and durable local tabs | Real WKWebView against fixture origins; accurate URL/error state, keyboard and focus, open/switch/reorder/close/undo; crash-safe restart across normal close, quit and forced exit; measurable startup and resource budget. Read the board seed below. |
| 2 | Spaces, pins and pinned groups | Create/rename/reorder/move with stable identity, group hierarchy and correct pin-home behavior; no deletion on hibernation or window close; keyboard and VoiceOver; versioned export/import round trip complete. |
| 3 | Daily-driver fundamentals | Data-store/profile and private isolation, browser permissions, downloads, local history/bookmarks, find/zoom and critical utility. Pass site/file/permission fixture matrix and document constraints on passkeys, media and DRM. |
| 4 | Chrome extensions | First supported Store extensions install from the app, permissions update safely and runtime/lifecycle regressions pass on minimum/current macOS. Publish matrix and known gaps. No sideload-only fallback presented as done. |
| 5 | Continuity | Signed CloudKit pilot with separate environments; offline merge, delete, account-switch and restore drills; supported mobile companion only after approval and parity validation. Deploy eligible optional infrastructure to Railway after readiness gates; hosted sync remains gated. |
| 6 | MCP and opt-in assistant | Local read-only scoped developer tools, explicit trust boundaries and no private/credential leakage; run deterministic safety and valued-use evals. Add user-visible context approval before provider requests; no action mode until reviewed. |
| 7 | Polished release | Clean machine install and verified update/rollback, documented OS compatibility, staged Railway deployment for approved services, export under account-free and outage conditions, and no known data-loss, isolation or signing blockers. |

## GitHub Project seed: Feature 1

Epic: **Navigate and recover a local desktop session.** Scenario: on an offline-capable Mac, open local fixtures in a couple of tabs, work keyboard-first, close one, quit or crash, and return with order, selected tab and retained work intact. Dependencies: Foundation CI and WebKit minimum OS gate; no extensions, sync, AI, profile UI or mobile UI implementation.

| Issue proposal | Acceptance evidence |
| --- | --- |
| Native window + WebKit navigation boundary | Fixture HTTPS and local navigation, redirects, popup/external scheme policy, truthful origin, errors and back/forward/reload/stop; renderer crash doesn’t crash shell. |
| Address field and keyboard-first tabs | Valid URL vs search rules, no keystrokes sent before commit by default, switching/reorder/undo and focus transitions tested with keyboard, IME and VoiceOver. |
| Portable tab model and atomic session store | Stable tab IDs, order and selection; restart after quit/window close, forced exit and corrupt snapshot recovery; migration fixture and private state exclusion. |
| Lazy restore and performance baselines | No web view for dormant tabs before needed; record startup and first navigation, 1/20/100-tab footprint and background CPU on reference Mac; publish methodology and enforce agreed budgets. |
| Feature exit verification | macOS UI fixture workflows plus heavy-tab and keyboard personas; no flaky critical path or open data-loss defect. Manual VoiceOver and clean state restore report on minimum and current supported systems. |

On the board keep one issue per independently verifiable outcome: parent epic, owner, status, dependency, one paragraph of scope, checklist of acceptance evidence, and link here. Set status when starting, blocked, in review or done; link PRs and close only when the gate is met. Subsequent epic seeds are in the table above—split into tasks only once the prior gate is close.
