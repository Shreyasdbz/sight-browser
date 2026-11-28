# 0001: Use system WebKit on macOS

**Status:** WebKit remains the baseline. [ADR 0009](0009-engine-choice.md) supersedes the original single-engine restriction.

**Context:** Small install, low resource use and support for Chrome extensions are all goals; the engine choice cannot guarantee all three.

**Decision:** Use system WKWebView on Apple silicon (arm64) only. Set macOS 15.4 as the minimum because it provides public WKWebExtension APIs; do not build an Intel or universal binary. Do not depend on WebKit private APIs or ship a second engine. Use OS-backed security updates and publish the supported OS/patch policy.

**Alternatives and consequences:** Chromium/CEF gives more Chromium primitives but bundles a browser runtime, requires a patch pipeline, and still needs validation of the chosen embedder’s extension and Store support. A custom WebKit fork increases upstream maintenance. WebKit gives low distribution overhead but not a full Safari implementation. If a representative Chrome-extension set or core web compatibility is infeasible, re-open the engine decision with evidence rather than removing a requirement. See [platform gates](../research/platform.md).
