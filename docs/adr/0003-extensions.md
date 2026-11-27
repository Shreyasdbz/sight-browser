# 0003: Ship built-in Chrome extension installation for a supported subset

**Status:** Proposed; technical and Store policy feasibility required.

**Decision:** A first-party Chrome Web Store install flow on macOS is a release gate. Prefer locally verified CRX3 ingestion and public WKWebExtension APIs with no intermediary mirror. Disclose versioned compatibility; give users per-site grants and enforce permission re-approval on expansion. Store selection is opt-in; “out of the box” means no separate browser or loader, not preinstalled extensions.

**Alternatives and consequences:** Unpacked dev fixtures are useful but are not the release solution. An unrestricted Chrome-API compatibility layer adds ongoing security and compatibility obligations. Defer native messaging and other high-risk or incompatible APIs unless independently designed and tested. If the Store path or supported set cannot be established, revisit the product and engine choice. See [extension gates](../research/platform.md#extensions).
