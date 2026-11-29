// SPDX-License-Identifier: MPL-2.0
// Run with Node 22+ and the macOS arm64 cefclient executable from the pinned CEF distribution.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, realpath, rm } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { protocol } from './cef-pipe.mjs';

if (process.argv.length !== 3) throw new Error('Pass cefclient.app/Contents/MacOS/cefclient');
const executable = await realpath(process.argv[2]);
assert.equal(basename(executable), 'cefclient');
const info = join(dirname(executable), '..', 'Info.plist');
const bundleID = execFileSync('/usr/bin/plutil', ['-extract', 'CFBundleIdentifier', 'raw', info], { encoding: 'utf8' });
assert.equal(bundleID.trim(), 'org.cef.cefclient', 'Use the CEF sample application');
const profile = await mkdtemp(join(tmpdir(), 'sight-origin-storage-'));
const servers = [];
let requests = 0;

// The child is a normal cross-site web document. Its parent only receives fixture booleans.
const partitionFrame = `<!doctype html><script>
(async () => {
  const marker = new URL(location.href).searchParams.get('marker');
  if (new URL(location.href).searchParams.has('localOnly')) {
    if (location.hash === '#seed') localStorage.setItem('partition', marker);
    return [localStorage.getItem('partition') === marker];
  }
  if (location.hash === '#seed') {
    localStorage.setItem('partition', marker);
    await new Promise((yes, no) => {
      const db = indexedDB.open('partition', 1);
      db.onupgradeneeded = () => db.result.createObjectStore('notes').put(marker, 'key');
      db.onsuccess = () => { db.result.close(); yes(); };
      db.onerror = no;
    });
  }
  const exists = (await indexedDB.databases()).some(db => db.name === 'partition');
  const matches = exists && await new Promise((yes, no) => {
    const request = indexedDB.open('partition');
    request.onerror = no;
    request.onsuccess = () => {
      const db = request.result;
      const read = db.transaction('notes').objectStore('notes').get('key');
      read.onerror = no;
      read.onsuccess = () => { db.close(); yes(read.result === marker); };
    };
  });
  return [localStorage.getItem('partition') === marker, exists, matches];
})().then(state => parent.postMessage(state, new URL(document.referrer).origin),
          () => parent.postMessage([], new URL(document.referrer).origin));
</script>`;

async function fixtureOrigin(host = '127.0.0.1') {
  const server = createServer((request, response) => {
    requests++;
    if (request.url === '/worker.js') {
      response.writeHead(200, { 'Content-Type': 'application/javascript' });
      response.end("self.addEventListener('activate', e => e.waitUntil(clients.claim()));");
    } else {
      response.writeHead(200, { 'Content-Type': 'text/html', 'Cache-Control': 'no-store' });
      // A late default favicon fetch would be counted as traffic from the subsequent inventory.
      const page = '<!doctype html><link rel="icon" href="data:,"><title>Origin storage fixture</title>';
      response.end(request.url.split('?')[0] === '/partition-frame' ? partitionFrame : page);
    }
  });
  servers.push(server);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return 'http://' + host + ':' + server.address().port;
}

async function until(check, reason) {
  const deadline = Date.now() + 10000;
  do {
    const value = await check();
    if (value) return value;
    await delay(50);
  } while (Date.now() < deadline);
  throw new Error(reason);
}

async function evaluate(cdp, session, expression) {
  const { result, exceptionDetails } = await cdp.send('Runtime.evaluate', {
    expression, returnByValue: true, awaitPromise: true,
  }, session);
  if (exceptionDetails) throw new Error('Fixture evaluation failed: ' + exceptionDetails.text);
  return result.value;
}

async function inPage(cdp, url, run, browserContextId) {
  const { targetId } = await cdp.send('Target.createTarget', { url, browserContextId });
  try {
    const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
    const ready = 'document.readyState === "complete" && location.href === ' + JSON.stringify(url);
    await until(() => evaluate(cdp, sessionId, ready), 'Fixture navigation timed out');
    return await run(sessionId);
  } finally {
    await cdp.send('Target.closeTarget', { targetId });
    await until(async () => !(await cdp.send('Target.getTargets')).targetInfos.some(t => t.targetId === targetId),
      'Fixture tab did not close');
  }
}

// Capture a live fixture's engine-issued key to test deletion independently of cold discovery.
async function fixtureFrameKey(cdp, url) {
  const child = await until(async () => (await cdp.send('Target.getTargets')).targetInfos
    .find(target => target.type === 'iframe' && target.url === url.href), 'Missing fixture iframe');
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId: child.targetId, flatten: true });
  const { frameTree } = await cdp.send('Page.getFrameTree', {}, sessionId);
  const { storageKey } = await cdp.send('Storage.getStorageKeyForFrame', { frameId: frameTree.frame.id }, sessionId);
  return storageKey;
}

async function checkPartition(cdp, top, embedded, { seed = false, database = true, local = true,
  localOnly = false, captureKey = false, browserContextId } = {}) {
  return inPage(cdp, top + '/', async session => {
    const frameURL = new URL('/partition-frame', embedded);
    frameURL.searchParams.set('marker', (browserContextId ? 'private-' : 'regular-') + new URL(top).hostname);
    if (localOnly) frameURL.searchParams.set('localOnly', '1');
    if (seed) frameURL.hash = 'seed';
    const probe = `new Promise(resolve => {
      const frame = document.createElement('iframe');
      frame.src = ${JSON.stringify(frameURL.href)};
      addEventListener('message', event => {
        if (event.source === frame.contentWindow && event.origin === new URL(frame.src).origin) resolve(event.data);
      });
      document.body.append(frame);
    })`;
    assert.deepEqual(await evaluate(cdp, session, probe), localOnly ? [local] : [local, database, database],
      'Unexpected cross-site partition data');
    if (captureKey) return fixtureFrameKey(cdp, frameURL);
  }, browserContextId);
}

async function withBrowser(run) {
  const child = spawn(executable, [
    '--use-mock-keychain', '--disable-background-networking', '--disable-extensions',
    '--remote-debugging-pipe', '--window-size=1280,840', '--url=about:blank',
    '--cache-path=' + profile, '--user-data-dir=' + profile,
  ], { cwd: profile, stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'] });
  const closed = once(child, 'close');
  const cdp = protocol(child);
  try {
    const { product } = await cdp.send('Browser.getVersion');
    console.log('Testing ' + product);
    const initial = await until(async () => (await cdp.send('Target.getTargets')).targetInfos
      .find(target => target.type === 'page' && target.url === 'about:blank'), 'CEF initial window');
    await run(cdp);
    // Closing the final native window lets CEF shut down its profile normally.
    await cdp.send('Target.closeTarget', { targetId: initial.targetId });
    const [code] = await Promise.race([closed, delay(10000, [], { ref: false })]);
    assert.equal(code, 0, 'cefclient did not quit cleanly');
  } finally {
    if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
    await closed;
  }
}

const seedDatabase = `new Promise((resolve, reject) => {
  const request = indexedDB.open('fixture', 1);
  request.onupgradeneeded = () => request.result.createObjectStore('notes').put('fixture value', 'key');
  request.onerror = reject;
  request.onsuccess = () => { request.result.close(); resolve(true); };
})`;
const seedMixed = `(async () => {
  localStorage.setItem('fixture', 'kept');
  document.cookie = 'sightFixture=kept; Max-Age=86400; Path=/';
  await ${seedDatabase};
  await (await caches.open('fixture')).put('/saved', new Response('fixture data'));
  await navigator.serviceWorker.register('/worker.js');
  await navigator.serviceWorker.ready;
})()`;
const state = `(async () => [
  localStorage.getItem('fixture') === 'kept', (await indexedDB.databases()).some(db => db.name === 'fixture'),
  await caches.has('fixture'), (await navigator.serviceWorker.getRegistrations()).length === 1,
  document.cookie.split('; ').includes('sightFixture=kept')
])()`;
const full = [true, true, true, true, true];

// The diagnostics are internal Chromium pages in a fresh sample profile. Return metadata only.
const quotaKeys = `(async () => {
  const {QuotaInternalsBrowserProxy} = await import('./quota_internals_browser_proxy.js');
  const {entries} = await QuotaInternalsBrowserProxy.getInstance().retrieveBucketsTable();
  return entries.map(entry => entry.storageKey);
})()`;
const settingsInventory = `(async () => {
  const {addWebUiListener, removeWebUiListener, sendWithPromise} = await import('chrome://resources/js/cr.js');
  return new Promise((resolve, reject) => {
    const listener = addWebUiListener('onStorageListFetched', groups => {
      removeWebUiListener(listener);
      resolve(groups.flatMap(group => group.origins.map(row => ({
        group: group.groupingKey, origin: row.origin, partitioned: row.isPartitioned, usage: row.usage,
        fields: Object.keys(row),
      }))));
    });
    sendWithPromise('getAllSites').catch(reject);
  });
})()`;

// Chromium's own database diagnostic groups backing-store buckets by full storage key.
// Return only what a cleanup inventory needs. Database names, paths and values stay out.
async function databaseFootprints(cdp) {
  const before = requests;
  const rows = await inPage(cdp, 'chrome://indexeddb-internals/', session => evaluate(cdp, session, `(async () => {
    const {IdbInternalsHandler} = await import('./indexed_db_internals.mojom-webui.js');
    const {error, partitions} = await IdbInternalsHandler.getRemote().getAllBucketsAcrossAllStorageKeys();
    if (error !== null) throw new Error('IndexedDB metadata unavailable');
    return partitions.flatMap(p => p.originList.flatMap(({origin, storageKeys}) => storageKeys.map(group => ({
      origin: new URL(origin.scheme + '://' + origin.host + ':' + origin.port).origin,
      key: group.serializedStorageKey,
      topHost: group.topLevelSite.siteAsOrigin.host,
      bytes: group.buckets.reduce((total, b) => total + b.size, 0n).toString(),
    }))));
  })()`));
  assert.equal(requests, before, 'IndexedDB inventory contacted a fixture site');
  assert.equal(new Set(rows.map(row => row.key)).size, rows.length, 'Duplicate storage key');
  return rows;
}

function embeddedKey(rows, origin, top) {
  // These loopback hosts are distinct schemeful sites. Use the engine-issued key for removal.
  const matches = rows.filter(row => row.origin === origin && row.topHost === new URL(top).hostname);
  assert.equal(matches.length, 1, 'Expected one IndexedDB footprint for this embedded site');
  assert.notEqual(matches[0].key, origin + '/');
  return matches[0].key;
}

async function clearStorage(cdp, key, category) {
  const before = requests;
  await inPage(cdp, 'about:blank', session => cdp.send('Storage.clearDataForStorageKey', {
    storageKey: key, storageTypes: category,
  }, session));
  assert.equal(requests, before, category + ' removal contacted a fixture site');
}

try {
  const target = await fixtureOrigin();
  const sibling = await fixtureOrigin();
  // Cookies are shared across ports. Use a separate loopback host for single-category fixtures.
  const localOnly = await fixtureOrigin('localhost');
  const databaseOnly = await fixtureOrigin('localhost');
  const cacheOnly = await fixtureOrigin('localhost');
  const deletedDatabase = await fixtureOrigin('localhost');
  const localChild = await fixtureOrigin();
  const otherEmbeddingSite = await fixtureOrigin('other.localhost');
  const privateOnly = await fixtureOrigin();
  const embeddingSite = await fixtureOrigin('localhost');
  const sources = { target, sibling, localOnly, databaseOnly };
  const inspect = (cdp, origin) => inPage(cdp, origin + '/', session => evaluate(cdp, session, state));

  let selectedPartition, selectedLocal, siblingLocal;
  await withBrowser(async cdp => {
    for (const origin of [target, sibling]) {
      await inPage(cdp, origin + '/', session => evaluate(cdp, session, seedMixed));
      assert.deepEqual(await inspect(cdp, origin), full);
    }
    // Keep these single-category origins free from incidental quota API calls before inventory.
    await inPage(cdp, localOnly + '/', async session => {
      assert.equal(await evaluate(cdp, session, 'document.cookie'), '');
      await evaluate(cdp, session, "localStorage.setItem('fixture', 'kept')");
    });
    await inPage(cdp, databaseOnly + '/', async session => {
      assert.equal(await evaluate(cdp, session, 'document.cookie'), '');
      await evaluate(cdp, session, seedDatabase);
    });
    await inPage(cdp, cacheOnly + '/', session => evaluate(cdp, session,
      "caches.open('fixture').then(cache => cache.put('/saved', new Response('fixture data')))"));
    await inPage(cdp, deletedDatabase + '/', async session => {
      await evaluate(cdp, session, seedDatabase);
      assert.equal(await evaluate(cdp, session, `(async () => {
        await new Promise((yes, no) => {
          const deletion = indexedDB.deleteDatabase('fixture');
          deletion.onsuccess = yes;
          deletion.onerror = no;
        });
        return (await indexedDB.databases()).length;
      })()`), 0);
    });
    await checkPartition(cdp, embeddingSite, target, { seed: true });
    await checkPartition(cdp, otherEmbeddingSite, target, { seed: true });
    await cdp.send('Target.setDiscoverTargets', { discover: true });
    selectedLocal = await checkPartition(cdp, embeddingSite, localChild, { seed: true, localOnly: true, captureKey: true });
    siblingLocal = await checkPartition(cdp, otherEmbeddingSite, localChild, { seed: true, localOnly: true, captureKey: true });
    assert.ok(selectedLocal && siblingLocal && selectedLocal !== siblingLocal);
    await inPage(cdp, localChild + '/', session => evaluate(cdp, session, "localStorage.setItem('first', 'first-party')"));
    await inPage(cdp, target + '/', async session => {
      const markers = await evaluate(cdp, session, `(async () => [
        localStorage.getItem('partition'), (await indexedDB.databases()).some(db => db.name === 'partition')
      ])()`);
      assert.deepEqual(markers, [null, false], 'Fixture did not create a separate storage partition');
    });
  });

  await withBrowser(async cdp => {
    const { browserContextId } = await cdp.send('Target.createBrowserContext', { disposeOnDetach: true });
    try {
      await inPage(cdp, privateOnly + '/', session => evaluate(cdp, session, seedMixed), browserContextId);
      await inPage(cdp, target + '/', session => evaluate(cdp, session, seedMixed), browserContextId);
      const before = requests;
      const settings = await inPage(cdp, 'chrome://settings/content/all', session => evaluate(cdp, session, settingsInventory));
      const quota = await inPage(cdp, 'chrome://quota-internals/', session => evaluate(cdp, session, quotaKeys));
      assert.ok(!settings.some(row => row.origin === privateOnly + '/'), 'Settings included private storage');
      const embeddedLocal = settings.filter(row => row.origin === localChild + '/' && row.partitioned);
      assert.deepEqual(embeddedLocal.map(row => row.group).sort(),
        [embeddingSite, otherEmbeddingSite].map(top => 'etld:' + new URL(top).hostname).sort());
      const localRow = settings.find(row => row.origin === localOnly + '/' && !row.partitioned);
      const cacheRow = settings.find(row => row.origin === cacheOnly + '/' && !row.partitioned);
      assert.ok(localRow?.usage > 0 && cacheRow?.usage > 0, 'Expected positive usage for both single-category controls');
      // These are the fields on the pinned engine. Revisit the adapter decision if Chromium exposes more.
      const fields = ['engagement', 'hasPermissionSettings', 'isInstalled', 'isPartitioned', 'numCookies', 'origin', 'usage'];
      for (const row of [localRow, cacheRow, ...embeddedLocal]) {
        assert.deepEqual(row.fields.sort(), fields, 'Review the changed Settings inventory contract');
        assert.ok(row.usage > 0);
      }
      assert.ok(!quota.includes(selectedLocal) && !quota.includes(siblingLocal), 'Requalify local storage in quota buckets');
      console.log('Settings reports aggregate bytes and domain groups for both local-only partitions; quota lists neither');
      for (const [name, rows] of [
        ['Quota buckets', quota],
        ['Settings origins', settings.filter(row => !row.partitioned).map(row => row.origin)],
      ]) {
        assert.ok(!rows.includes(privateOnly + '/'), name + ' included a private-only origin');
        assert.ok(rows.includes(target + '/') && rows.includes(sibling + '/'), name + ' missed mixed storage');
        const missing = Object.entries(sources).filter(([, origin]) => !rows.includes(origin + '/'));
        console.log(name + ' missing fixture origins: ' + (missing.map(([label]) => label).join(', ') || 'none'));
      }
      assert.equal(requests, before, 'Inventory contacted a fixture site');
      const expected = full.slice();
      await inPage(cdp, 'about:blank', async session => {
        const { usageBreakdown } = await cdp.send('Storage.getUsageAndQuota', { origin: databaseOnly }, session);
        const db = usageBreakdown.find(row => row.storageType === 'indexeddb');
        assert.ok(db && Number.isSafeInteger(db.usage) && db.usage >= 0);
        console.log('IndexedDB-only origin reported ' + db.usage + ' bytes');
        const rows = await databaseFootprints(cdp);
        for (const origin of [target, sibling, databaseOnly]) {
          const row = rows.find(r => r.key === origin + '/');
          assert.ok(row && BigInt(row.bytes) >= 0n, 'Closed IndexedDB footprint missing');
        }
        const footprint = rows.find(row => row.key === databaseOnly + '/');
        console.log('IndexedDB-only backing store reported ' + footprint.bytes + ' bytes');
        for (const origin of [cacheOnly, localOnly, privateOnly]) {
          assert.ok(!rows.some(row => row.origin === origin), 'Non-IndexedDB or private site in inventory');
        }
        const residual = rows.find(row => row.key === deletedDatabase + '/');
        console.log('Deleted last database: ' + (residual ? residual.bytes + ' backing-store bytes remain' : 'no footprint'));
        selectedPartition = embeddedKey(rows, target, embeddingSite);
        assert.notEqual(selectedPartition, embeddedKey(rows, target, otherEmbeddingSite));
        // A future runtime may support these off-page. Surface unexpected protocol failures.
        for (const [method, origin, resultField] of [
          ['IndexedDB.requestDatabaseNames', databaseOnly, 'databaseNames'],
          ['CacheStorage.requestCacheNames', sibling, 'caches'],
        ]) {
          try {
            const result = await cdp.send(method, { storageKey: origin + '/' }, session);
            assert.ok(result[resultField].length > 0, method + ' missed known storage');
            console.log(method + ' found storage without an open document');
          } catch (error) {
            if (!/No document for given frame found|No frame found for given storage key/.test(error.message)) throw error;
            console.log(method + ' requires an open document');
          }
        }
        for (const [category, index] of [['indexeddb', 1], ['cache_storage', 2], ['service_workers', 3], ['local_storage', 0]]) {
          const beforeClear = requests;
          await cdp.send('Storage.clearDataForStorageKey', { storageKey: target + '/', storageTypes: category }, session);
          assert.equal(requests, beforeClear, 'Removal contacted a fixture site');
          if (category === 'indexeddb') {
            const rows = await databaseFootprints(cdp);
            assert.ok(!rows.some(row => row.key === target + '/'), 'Cleared first-party footprint still listed');
            assert.equal(embeddedKey(rows, target, embeddingSite), selectedPartition);
          }
          expected[index] = false;
          assert.deepEqual(await inspect(cdp, target), expected, category + ' scope');
        }
      });
      assert.deepEqual(await inspect(cdp, sibling), full);
      const privateState = await inPage(cdp, target + '/', session => evaluate(cdp, session, state), browserContextId);
      assert.deepEqual(privateState, full);
    } finally {
      await cdp.send('Target.disposeBrowserContext', { browserContextId });
    }
  });

  await withBrowser(async cdp => {
    const rows = await databaseFootprints(cdp);
    assert.ok(!rows.some(row => row.key === target + '/'), 'First-party footprint returned after restart');
    assert.equal(embeddedKey(rows, target, embeddingSite), selectedPartition);
    assert.deepEqual(await inspect(cdp, target), [false, false, false, false, true]);
    await checkPartition(cdp, embeddingSite, target);
    assert.equal(await inPage(cdp, localOnly + '/', session => evaluate(cdp, session, "localStorage.getItem('fixture')")), 'kept');
    assert.equal(await inPage(cdp, databaseOnly + '/', session =>
      evaluate(cdp, session, "indexedDB.databases().then(dbs => dbs.some(db => db.name === 'fixture'))")), true);

    await inPage(cdp, target + '/', session => evaluate(cdp, session, seedDatabase));
    const { browserContextId } = await cdp.send('Target.createBrowserContext', { disposeOnDetach: true });
    try {
      await checkPartition(cdp, embeddingSite, target, { seed: true, browserContextId });
      await checkPartition(cdp, embeddingSite, target);
      await clearStorage(cdp, selectedPartition, 'indexeddb');
      const residual = rows.find(row => row.key === deletedDatabase + '/');
      if (residual) await clearStorage(cdp, residual.key, 'indexeddb');
      const remaining = await databaseFootprints(cdp);
      assert.ok(!remaining.some(r => r.key === selectedPartition || r.key === deletedDatabase + '/'));
      assert.ok(remaining.some(r => r.key === target + '/'));
      assert.equal(embeddedKey(remaining, target, otherEmbeddingSite), embeddedKey(rows, target, otherEmbeddingSite));
      await checkPartition(cdp, embeddingSite, target, { browserContextId });
    } finally {
      await cdp.send('Target.disposeBrowserContext', { browserContextId });
    }
  });

  await withBrowser(async cdp => {
    const rows = await databaseFootprints(cdp);
    assert.ok(!rows.some(r => r.key === selectedPartition || r.key === deletedDatabase + '/'));
    await checkPartition(cdp, embeddingSite, target, { database: false });
    await checkPartition(cdp, otherEmbeddingSite, target);
    assert.deepEqual(await inspect(cdp, target), [false, true, false, false, true]);
    assert.equal(await inPage(cdp, cacheOnly + '/', session => evaluate(cdp, session, "caches.has('fixture')")), true);
    // Clear the mixed partition after its original IndexedDB assertions. Check the private copy
    // under the same top-level site, and a separate key learned from a local-storage-only frame.
    const mixed = embeddedKey(rows, target, otherEmbeddingSite);
    const { browserContextId } = await cdp.send('Target.createBrowserContext', { disposeOnDetach: true });
    try {
      await checkPartition(cdp, otherEmbeddingSite, target, { seed: true, browserContextId });
      await checkPartition(cdp, embeddingSite, localChild, { seed: true, localOnly: true, browserContextId });
      await clearStorage(cdp, mixed, 'local_storage');
      await clearStorage(cdp, selectedLocal, 'local_storage');
      await checkPartition(cdp, otherEmbeddingSite, target, { browserContextId });
      await checkPartition(cdp, embeddingSite, localChild, { localOnly: true, browserContextId });
    } finally {
      await cdp.send('Target.disposeBrowserContext', { browserContextId });
    }
    console.log('PASS cold IndexedDB inventory, embedded-key removal, private isolation and surviving partition after restart');
  });
  await withBrowser(async cdp => {
    const before = requests;
    const settings = await inPage(cdp, 'chrome://settings/content/all', session => evaluate(cdp, session, settingsInventory));
    const remaining = settings.filter(row => row.origin === localChild + '/' && row.partitioned);
    assert.deepEqual(remaining.map(row => row.group), ['etld:' + new URL(otherEmbeddingSite).hostname]);
    assert.equal(requests, before, 'Cold remeasurement contacted a site');
    await checkPartition(cdp, embeddingSite, localChild, { localOnly: true, local: false });
    await checkPartition(cdp, otherEmbeddingSite, localChild, { localOnly: true });
    assert.equal(await inPage(cdp, localChild + '/', session => evaluate(cdp, session, "localStorage.getItem('first')")), 'first-party');
    await checkPartition(cdp, otherEmbeddingSite, target, { local: false });
    await checkPartition(cdp, embeddingSite, target, { database: false });
    assert.deepEqual(await inspect(cdp, target), [false, true, false, false, true]);
    // Visiting the sibling can schedule a background worker update after the tab closes.
    assert.deepEqual(await inspect(cdp, sibling), full);
    console.log('PASS embedded local-storage removal, surviving database value, sibling, first-party, cookie, private and restart');
  });
  console.log('PASS exact first-party storage-key removal, cookie, sibling, private and cross-site partition isolation, and restart');
} finally {
  for (const server of servers) server.close();
  await rm(profile, { recursive: true, force: true, maxRetries: 3 });
}
