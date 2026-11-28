# 0003: Ship built-in Chrome extension installation for a supported subset

**Status:** Accepted as a product requirement. Compatibility and the Store install path remain unverified.

**Decision:** A first-party Chrome Web Store install flow on macOS is a release gate. Prefer locally verified CRX3 ingestion and public WKWebExtension APIs with no intermediary mirror. Disclose versioned compatibility; give users per-site grants and enforce permission re-approval on expansion. Store selection is opt-in; “out of the box” means no separate browser or loader, not preinstalled extensions.

## Store distribution decision pending

The [Chrome Web Store Developer Agreement](https://developer.chrome.com/docs/webstore/program-policies/terms) (§4.4.2) limits access outside Google's provided interface absent separate permission; its default publisher-to-user license (§5.2) refers to use in connection with Google Chrome and allows publisher-specific terms. These provisions are not approval for a third-party WebKit browser. [#30](https://github.com/Shreyasdbz/sight-browser/issues/30) must document an approved install and update interface and applicable publisher rights before Sight requests a Store package. A valid CRX3 signature authenticates a package under the selected trust policy; it does not authorize distribution or use.

Until that gate clears, Sight may normalize public listing URLs without fetching packages and exercise public WebKit APIs with first-party fixtures. Do not scrape, impersonate Chrome, mirror, repackage, or treat an unpacked loader as the Store install solution. If approval is unavailable, return to the product/engine decision with the affected workflows and alternatives rather than weakening this gate.

## Must-have launch extensions

| Extension | Required workflow to demonstrate |
| --- | --- |
| [1Password](https://chromewebstore.google.com/detail/aeblfdkhhhdcdjpifhhbdiojplfjncoa) | Unlock a test vault, fill a fixture sign-in and verify any required desktop-app pairing via vendor-supported integration. |
| [Bitwarden](https://chromewebstore.google.com/detail/nngceckbapebfimnlniiiahkandclblb) | Unlock a test vault and fill credentials on an approved fixture origin; deny access after revocation. |
| [uBlock Origin Lite](https://chromewebstore.google.com/detail/ddkjiahejlhfcafbddmgiahcphecmpfh) | Block expected fixture requests using declarative rules and verify how site exemptions change behavior. |
| [Dark Reader](https://chromewebstore.google.com/detail/eimadpbcbfnmbkopoojfekhnkhdbieeh) | Toggle styling on a fixture page and keep profile/site preferences across restart. |
| [Grammarly](https://chromewebstore.google.com/detail/kbfnbcaeplbcioakkpcpgfkobkghlhen) | Show and apply a suggestion in a non-sensitive editable fixture with explicit host access; verify revocation. |
| [React Developer Tools](https://chromewebstore.google.com/detail/fmkadmapgofadopljbjfkapdkoienihi) | Inspect a fixture app’s component tree through a supported developer panel. |
| [Redux DevTools](https://chromewebstore.google.com/detail/lmhkpmbekcpmknklioeibfkpmmfibljd) | Inspect action and state changes in an instrumented fixture app. |

Record store ID, version, macOS build, required APIs and install/update/disable results for each. Compare with Chrome and publish gaps. Password-manager pairing and developer panels are explicit risk spikes, not assumed WebKit features. If one of these workflows is blocked by vendor, policy or platform constraints, document the blocker and get an explicit product decision before marking the feature complete; don't silently swap in an unrelated extension.

**Alternatives and consequences:** Unpacked dev fixtures are useful but are not the release solution. An unrestricted Chrome-API compatibility layer adds ongoing security and compatibility obligations. Defer native messaging and other high-risk or incompatible APIs unless independently designed and tested. If the Store path or supported set cannot be established, revisit the product and engine choice. See [extension gates](../research/platform.md#extensions).
