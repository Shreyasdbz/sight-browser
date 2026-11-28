// SPDX-License-Identifier: MPL-2.0
if (fixtureURLs.includes(location.href)) {
  document.addEventListener('DOMContentLoaded', () => {
    document.documentElement.dataset.sightFixture = chrome.runtime.getManifest().version;
  }, { once: true });
}
