// SPDX-License-Identifier: MPL-2.0
#pragma once

// Evaluated only in the fixed serviceworker-internals document. Never return script URLs,
// clients, console events, internal extension registrations or the profile's disk path.
constexpr char workerInspection[] = R"JS(async function(expectedPath, reviewed) {
  if (location.href !== 'chrome://serviceworker-internals/' || !expectedPath) throw Error();
  const {addWebUiListener, removeWebUiListener, sendWithPromise} = await import('chrome://resources/js/cr.js');
  const {registrations, partition} = await new Promise(resolve => {
    const listener = addWebUiListener('partition-data', (data, partition, path) => {
      if (path !== expectedPath) return;
      removeWebUiListener(listener);
      resolve({registrations: data.storedRegistrations, partition});
    });
    chrome.send('getAllRegistrations');
  });
  if (!Number.isInteger(partition) || !Array.isArray(registrations) || registrations.length > 4096) throw Error();
  const rows = [];
  const chosen = new Set(reviewed);
  const commands = [];
  const seen = new Set();
  for (const r of registrations) {
    // Leave the browser's own component extensions out of site storage management.
    const scope = new URL(r.scope);
    if (scope.protocol !== 'http:' && scope.protocol !== 'https:') continue;
    const origin = scope.origin;
    const key = r.storage_key;
    const top = r.top_level_site;
    const firstParty = key === origin + '/';
    if (r.origin !== origin || typeof top !== 'string' || new URL(top).origin !== top ||
        (!firstParty && key !== origin + '/^0' + top) || typeof r.registration_id !== 'string' ||
        !/^[0-9]+$/.test(r.registration_id) || r.scope.length > 4096 || key.length > 4096) throw Error();
    const identity = JSON.stringify([key, r.scope]);
    const token = JSON.stringify([key, r.scope, r.registration_id]);
    if (seen.has(identity)) throw Error();
    seen.add(identity);
    rows.push({token, scope: r.scope, embeddedUnder: firstParty ? '' : top});
    if (chosen.has(token)) commands.push({partition_id: partition, scope: r.scope, storage_key: key});
  }
  // An empty read can also mean the registry failed. Require the original registrations
  // to be present and a successful engine receipt for each removal.
  if (commands.length !== chosen.size) throw Error();
  if (chosen.size === 0) return rows;
  // The native visitor requests exactly one operation per receipt while its deadline is live.
  const cursor = commands.values();
  return {async removeNext() {
    const {value, done} = cursor.next();
    if (done) throw Error();
    return sendWithPromise('unregister', value);
  }};
})JS";
