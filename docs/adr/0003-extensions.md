# 0003: Ship built-in Chrome extension installation for a supported subset

**Status:** Accepted. The project owner chose the public update endpoint for initial installs. Native Store interoperability and vendor workflows remain unverified.

**Decision:** A first-party Chrome Web Store install flow on macOS is a release gate. Prefer locally verified CRX3 ingestion and public WKWebExtension APIs with no intermediary mirror. Disclose versioned compatibility; give users per-site grants and enforce permission re-approval on expansion. Store selection is opt-in; “out of the box” means no separate browser or loader, not preinstalled extensions.

## Store distribution decision

For [#30](https://github.com/Shreyasdbz/sight-browser/issues/30), the project owner chose Google's public update endpoint, `https://clients2.google.com/service/update2/crx`, without waiting for Google approval. Only an explicit fetch for a canonicalized Store listing makes a request. Sight verifies the CRX3 signature and rejects the package unless the signed ID and developer public-key hash match the requested ID. After bounded extraction, the user must approve the reviewed capabilities before loading; host access is separate and off by default. Debug builds also support **Load Unpacked Folder** for developer-owned fixtures, not as a Store fallback.

For developer RSA keys below 2048 bits, Sight also requires a valid P-256 signature from the production Chrome Web Store publisher key pinned by Chromium. All proofs still cover the same signed header and archive, and the developer proof must match the requested ID. [Chromium CRX3 verifier](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/components/crx_file/crx_verifier.cc)

**Risks:** The [Chrome Web Store Developer Agreement](https://developer.chrome.com/docs/webstore/program-policies/terms) (§4.4.2) limits access outside Google's provided interface absent separate permission; its default publisher-to-user license (§5.2) refers to use in connection with Google Chrome and allows publisher-specific terms. Terms remain ambiguous for this use, the public endpoint may change without notice, and Sight has no publisher relationship. A valid signature authenticates the package against its ID, not authorization or compatibility.

**Mitigations:** Keep one fetcher module, no mirror or telemetry, and pin the exact tested extension version in the [native evidence matrix](../engineering/feature-4-extensions.md#launch-workflow-matrix). A user-initiated fetch necessarily sends the ID to Google; it does not send browser cookies, browsing history, or profile identity.

## Verified updates

For [#34](https://github.com/Shreyasdbz/sight-browser/issues/34), an enabled Store installation in a regular profile can check for updates only through an explicit action. There are no startup checks, timers, or background updates to opt out of. Any future background checking requires a separate opt-in policy decision. Debug unpacked installs do not use the updater.

Re-verify CRX3, require the original extension ID and full SHA-256 developer key pin, and keep the existing publisher-proof requirement for legacy RSA. For a pre-updater installation, derive the pin from its stored manifest's key only if the key hashes to its extension ID. Otherwise require explicit reinstall review and reset site grants. Compare the signed manifest's numeric version, not the display label: do not replace an enrolled install with an equal or older Store version. Re-enrollment may reinstall the same version.

Use the numeric package version in the installed list and update review. Show the existing and offered versions, required capabilities, and changed permission and host declarations before activation. Compare each content script’s matches, exclusions, globs, frame settings and execution world together so that removing a restriction appears in review. Cancelling leaves the current package untouched. Approval does not grant new sites; keep only existing site grants that also match the replacement. A pending check or review cannot override disable, removal, revocation, profile changes, or private browsing.

Stage the new package at a stable profile-local path and publish it by atomically writing the active record after WebKit loads it. If activation or the record write fails, retain the previously committed package. On restore, discard unreferenced package folders. Keep at most one previously approved package for user-initiated rollback, and retain no grants that are absent from the current install. Rollback restores extension code and install metadata, not WebKit-managed extension data that the newer version may have migrated.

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
| [Apple iCloud Passwords](https://chromewebstore.google.com/detail/icloud-passwords/pejdijmoenmkgeppbflobdenhhabjlaj) | Pair using an Apple-supported path, fill a synthetic sign-in on an approved site, revoke access and check private exclusion. Record results for each engine. [#39](https://github.com/Shreyasdbz/sight-browser/issues/39) |

Record store ID, version, macOS build, required APIs and install/update/disable results for each. Compare with Chrome and publish gaps. Password-manager pairing and developer panels are explicit risk spikes, not assumed WebKit features. If one of these workflows is blocked by vendor, policy or platform constraints, document the blocker and get an explicit product decision before marking the feature complete; don't silently swap in an unrelated extension.

**Alternatives and consequences:** Unpacked dev fixtures are useful but are not the release solution. An unrestricted Chrome-API compatibility layer adds ongoing security and compatibility obligations. Defer native messaging and other high-risk or incompatible APIs unless independently designed and tested. If the Store path or supported set cannot be established, revisit the product and engine choice. See [extension gates](../research/platform.md#extensions).
