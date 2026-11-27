# 0006: Colocate products under apps and keep the Swift core portable

**Status:** Accepted.

**Context:** The macOS app ships first. iPhone should reuse the workspace semantics and tests, but not the Mac window, menu, shortcut, or responder implementation. Linux is the default development environment and cannot compile AppKit, SwiftUI or Apple WebKit.

**Decision:** Use lowercase filesystem paths `apps/macos` and `apps/ios`. Each owns its app entry point, platform bindings, entitlements, resources, Xcode project/schemes and UI/integration tests; iOS remains reserved. Both consume `packages/sight-core`, a standalone SwiftPM package exporting `SightCore` with pure Swift/Foundation code and Linux-testable contracts. The core cannot depend on either app or import Apple-only frameworks. Keep WebKit and UI platform-specific first; extract `SightWebKit` or `SightUI` packages only when a second app demonstrates a stable shared boundary. Avoid an umbrella `apple-core` that merges portable state with platform APIs.

Put all hostable products under `apps/` rather than introducing a top-level services directory. Name hosted backends with the `service-` prefix: reserve `apps/service-sync` for Railway sync. Reserve `apps/web-site` for the marketing website, not a backend. Neither product is scaffolded or imported by the native app. This keeps runnable products together while allowing independent builds and deploys. See [module layout](../architecture/overview.md#repository-layout).

## Alternatives and tradeoffs

| Option | Assessment |
| --- | --- |
| One multiplatform project in `apps/apple` | Convenient if SwiftUI chrome is nearly identical. Here window/responder behavior, provisioning, platform extensions and UI tests diverge, so one project risks conditional build rules that obscure boundaries. |
| Separate projects with local SwiftPM packages | Separates platform signing and build/test schedules while sharing the domain and its tests. Some project settings will be repeated; validate deployment targets consistently rather than sharing entire UI stacks. |
| XcodeGen or Tuist | Declarative graphs and generation can help at larger target counts, but add a versioned tool and setup step before either app can build. Start with committed `.xcodeproj` files and shared schemes as apps land. Revisit generation if duplicate settings or project conflicts become recurring. |

Use `swift test --package-path packages/sight-core` from Linux once the manifest exists; app projects reference that local package on Apple platforms. Do not introduce a root SwiftPM workspace, JS/Turbo workspace, or project generator before there is an actual consumer. Pinned Apple silicon GitHub macOS runners perform the real Xcode build and XCTest; approved macOS Devin sessions complement CI for interactive, minimum-OS and Apple-specific runs. Keep cross-surface fixtures and persona evals in `testing`; add shared tooling in `tools` only when used.
