// SPDX-License-Identifier: MPL-2.0
// sites.js names only this run's loopback fixture pages.
importScripts('sites.js');

async function probe(tab, version) {
  const url = new URL(tab.url);
  const granted = await chrome.permissions.contains({ origins: [url.origin + '/*'] });
  const injection = chrome.scripting.executeScript({
    target: { tabId: tab.id },
    args: [tab.url, version],
    func: (expectedURL, packageVersion) => {
      if (location.href !== expectedURL) return false;
      document.documentElement.dataset.installProbe = packageVersion;
      return true;
    }
  }).then(results => results.some(frame => frame.result === true) ? 'ran' : 'no matching frame',
          () => 'rejected');

  // A withheld script can wait for a user gesture. Probe all open tabs independently,
  // and distinguish that observation from a rejection. The page also displays late execution.
  let timer;
  const deadline = new Promise(resolve => { timer = setTimeout(() => resolve('pending'), 3000); });
  try {
    return { host: url.hostname, scheme: url.protocol, granted, result: await Promise.race([injection, deadline]) };
  } finally {
    clearTimeout(timer);
  }
}

chrome.runtime.onInstalled.addListener(async ({ reason }) => {
  const version = chrome.runtime.getManifest().version;
  const tabs = (await chrome.tabs.query({})).filter(tab => fixtureURLs.includes(tab.url));
  const attempts = await Promise.all(tabs.map(tab => probe(tab, version)));
  await chrome.storage.local.set({ observation: { version, reason, attempts } });
});
