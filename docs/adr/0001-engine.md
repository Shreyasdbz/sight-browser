# 0001: Use system WebKit on macOS

**Status:** Proposed pending the navigation, media and extension feasibility gates.

**Context:** Small install, low resource use and support for Chrome extensions are all goals; the engine choice cannot guarantee all three.

**Decision:** System WKWebView, proposed support floor macOS 15.4 because of public WKWebExtension. Do not depend on WebKit private APIs or ship a second engine. Use OS-backed security updates and publish the supported OS/patch policy.

**Alternatives and consequences:** Chromium/CEF gives more Chromium primitives but bundles a browser runtime, requires a patch pipeline, and still needs validation of the chosen embedder’s extension and Store support. A custom WebKit fork increases upstream maintenance. WebKit gives low distribution overhead but not a full Safari implementation. If a representative Chrome-extension set or core web compatibility is infeasible, re-open the engine decision with evidence rather than removing a requirement. See [platform gates](../research/platform.md).
