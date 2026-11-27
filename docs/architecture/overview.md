# System architecture

Sight’s first deliverable is a macOS desktop client, not a web UI hosted on Railway. Use Swift for a portable domain/store package and native SwiftUI/AppKit around system WebKit for the desktop shell, subject to platform feasibility and maintainer approval. Defer Apple account/entitlement work and iPhone builds. Keep core model tests free of WebKit so the Linux workflow can make progress without disguising platform gaps.

## Proposed layout

| Path | Owns |
| --- | --- |
| `apps/browser-desktop/` | macOS entry point; app/window orchestration, native UI, WebKit adapter, platform service bindings, macOS test target. Name follows the existing repo and isolates the platform behind a desktop boundary. |
| `apps/browser-mobile/` | Reserved, no production implementation yet. Later iPhone shell shares the domain and contracts, not window or responder code. |
| `packages/browser-core/` | Portable Swift package: tab/workspace state, navigation intent parsing, repository protocols and versioned interchange types. Add modules only when their boundaries are used. |
| `apps/web-site/`, `apps/sync-service/` | Suggested future Railway website and gated sync ingress; no dependency from desktop local flows. |
| `testing/` | Cross-surface fixtures, deterministic persona tasks and harness documentation; colocate unit suites with their modules. |
| `infra/`, `media/`, `docs/` | Deployment/runbooks, approved design assets, decisions and product planning respectively. |

No JavaScript root tool is required for Swift. Leave placeholder `package.json` and `turbo.json` alone until there's a concrete JS workspace need. Avoid a third macOS-specific app directory; revisit naming if a second desktop implementation is actually scheduled.

## Runtime seams and data flow

1. Native views emit explicit commands into a main-actor window/session coordinator, which applies domain transitions and renders state. WebKit events are reduced to typed navigation/page outcomes; only the platform adapter owns `WKWebView` and responds to delegate callbacks.
2. A window references selected tab and Space IDs. A Space is organization; a profile is the data-store boundary. Pins preserve a home destination separately from the active page URL. Glitches in web-content state cannot rewrite pin home without a user command.
3. Persistence is a serialized port with schema version, atomic snapshots and last-known-good recovery for the initial local client. Never overwrite unreadable or unknown newer state; surface recovery and preserve the original. Do not serialize private state or live page data. Move to SQLite only when history, migrations or mutation costs show the need.
4. View lifecycle states are dormant → loading → live, with recoverable termination and explicit discard paths. Discard does not close a tab. A screen capture is not a trustworthy snapshot of page state; default to app metadata and an intentional reload.
5. Native wrappers expose policy-checked tools, never a privileged object to page JS. Keep sync transport, model providers and extension execution outside domain package. Credentials live in the platform vault; services only receive what their contract says.

## Development and platform gates

On Linux run portable `swift test`, deterministic fixtures and docs/contract checks as these targets land. No macOS GUI build or signing on Linux. Use pinned GitHub Actions [macOS runners](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) for the actual Xcode build and XCTest smoke suite. Test minimum and current macOS using entitled test builds on dedicated Macs if hosted runner images do not cover the minimum OS, interactive accessibility, two-device iCloud or drift-sensitive performance. Do not confuse a Playwright WebKit site test with Sight’s integration test.

See the [ADR index](../adr/README.md), [platform feasibility gates](../research/platform.md) and [engineering checks](../engineering/quality.md).
