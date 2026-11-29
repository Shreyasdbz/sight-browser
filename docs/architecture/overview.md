# System architecture

Sight’s first deliverable is a native SwiftUI/AppKit desktop client using system WebKit on Apple silicon and macOS 15.4+. Defer Apple account/entitlement work and iPhone builds. The portable Swift core omits WebKit and UI so Linux can validate shared behavior without disguising platform gaps.

[ADR 0009](../adr/0009-engine-choice.md) adds Chromium as a product target. The current desktop client implements WebKit.

## Repository layout

| Path | Owns |
| --- | --- |
| `apps/macos/` | Current app target: native shell, windowing, WebKit adapter, platform bindings and macOS XCTest. Owns its Xcode project and shared schemes when implemented. |
| `apps/ios/` | Reserved for the later iPhone target, its own project and mobile UI tests. Shares core contracts, not native chrome. |
| `packages/sight-core/` | Standalone SwiftPM package for `SightCore`: tab/workspace state, navigation intent parsing, repository protocols and versioned interchange. Linux-testable; no AppKit, SwiftUI or WebKit imports. |
| `apps/web-site/` | Future Railway marketing site. Not scaffolded; deployable independently of hosted sync. |
| `apps/service-sync/` | Reserved backend name. Account-free workspace sync uses the [user’s folder](../adr/0010-workspace-folder.md) in the native app. |
| `testing/`, `tools/` | Cross-surface fixtures and persona evals; add shared tooling only as needed. Colocate unit tests with their package and platform tests with their app. |
| `infra/`, `media/`, `docs/` | Deployment/runbooks, approved design assets, decisions and product planning respectively. |

See the [layout ADR](../adr/0006-layout.md) for why each app owns its project and why shared UI/WebKit modules are deferred until real reuse. There is no root JavaScript or SwiftPM workspace.

## Runtime seams and data flow

1. Native views emit explicit commands into a main-actor window/session coordinator, which applies domain transitions and renders state. WebKit events are reduced to typed navigation/page outcomes; only the platform adapter owns `WKWebView` and responds to delegate callbacks.
2. A window owns an ordered set of Spaces, each with its own tab selection. A Space is organization; a profile is the data-store boundary. Pins preserve a home destination separately from the active page URL; closing a pinned page releases its renderer without removing the pin. Pinned group parent links stay within one Space and must form a forest.
3. Persistence is a serialized port with schema version, atomic snapshots and last-known-good recovery. Schema v2 wraps v1 tab state in the default Space without changing tab identities. Explicit workspace interchange uses the same validated envelope; import replaces the workspace only after confirmation, and neither path serializes private tabs or live page data. Never overwrite unreadable or unknown newer state; surface recovery and preserve the original. Move to SQLite only when history, migrations or mutation costs show the need.
   A split stores two to four ordered tab IDs and their width shares in its Space. The selected tab identifies the focused pane. Regular two-pane workspaces use the v3 pair format. Three- or four-pane regular groups require v4. An unopened shared pin or a shared pin with a distinct local tab identity requires v5. Other files without regular splits write v2. An older client can detect an unsupported version before writing. Private groups exist only in the running session.
4. View lifecycle states are dormant → loading → live, with recoverable termination and explicit discard paths. Discard does not close a tab. A screen capture is not a trustworthy snapshot of page state; default to app metadata and an intentional reload.
5. Native wrappers expose policy-checked tools, never a privileged object to page JS. Keep sync transport, model providers and extension execution outside domain package. Credentials live in the platform vault; services only receive what their contract says.
6. The macOS window shows one local profile at a time. The Default profile keeps the existing WebKit store and workspace path; named profiles use a WebKit store and workspace directory keyed by a UUID. Switching profiles drains pending workspace writes before releasing the old pages. Private tabs share a nonpersistent store only while that profile has private tabs open; closing the last one, switching profiles, or replacing the workspace releases the context. Private tabs are excluded from undo, export, and recovery.

## Development and platform gates

On Linux run `swift test --package-path packages/sight-core`, deterministic fixtures and docs/contract checks once the package lands. No macOS GUI build or signing on Linux. Use pinned Apple silicon GitHub Actions [macOS runners](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) for actual Xcode builds and XCTest smoke. Approved macOS Devin sessions complement CI for Apple-specific implementation and interactive testing. Use suitable entitled builds and hardware when the runner images do not cover the minimum OS, two-device iCloud or drift-sensitive performance. Do not confuse a Playwright WebKit site test with Sight’s integration test.

See the [ADR index](../adr/README.md), [platform feasibility gates](../research/platform.md) and [engineering checks](../engineering/quality.md).
