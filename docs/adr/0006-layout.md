# 0006: Keep desktop and reserved mobile app boundaries

**Status:** Proposed.

**Decision:** Retain `apps/browser-desktop` for the sole desktop target (macOS) and `apps/browser-mobile` for a later iPhone shell. Share behavior via portable Swift packages and fixtures, not a cross-platform UI layer or speculative OS directories. Build workflows may be per platform.

**Alternatives and consequences:** `apps/browser-macos` names the current platform more explicitly, but renaming the existing desktop placeholder offers little now and can wait until multiple implementations are approved. A monolithic app makes platform-free tests and parity harder. See [module layout](../architecture/overview.md#proposed-layout).
