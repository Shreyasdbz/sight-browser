// SPDX-License-Identifier: MPL-2.0
// Run with Node 22+ and the macOS arm64 cefclient executable from the pinned CEF distribution.
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { evaluate, fixtureFrameKey, inPage, sampleExecutable, withBrowser } from './storage-fixture-browser.mjs';

const executable = await sampleExecutable(process.argv[2]);
const root = await mkdtemp(join(tmpdir(), 'sight-cache-storage-'));
const regular = join(root, 'regular');
const named = join(root, 'named');
let requests = 0;

// These body reads establish ground truth in disposable fixture documents only.
async function cacheState(kind, marker, seed) {
  const bucketName = 'secondary';
  if (seed) {
    if (kind === 'adjacent') {
      const root = await navigator.storage.getDirectory();
      await root.getFileHandle('keep', { create: true });
    } else {
      await caches.open('empty');
      if (kind === 'mixed' || kind === 'responses') {
        await (await caches.open('responses')).put('/offline', new Response(marker));
      }
      if (kind === 'mixed') {
        localStorage.setItem('adjacent', marker);
        const bucket = await navigator.storageBuckets.open(bucketName);
        const dir = await bucket.getDirectory();
        const file = await dir.getFileHandle('keep', {create: true});
        const writer = await file.createWritable();
        await writer.write(marker);
        await writer.close();
        await (await bucket.caches.open('responses')).put('/offline', new Response('secondary-' + marker));
      }
    }
  }
  const names = (await caches.keys()).sort();
  const hasBucket = (await navigator.storageBuckets.keys()).includes(bucketName);
  const bucket = hasBucket && await navigator.storageBuckets.open(bucketName);
  const bucketNames = bucket ? (await bucket.caches.keys()).sort() : [];
  async function read(storage, names) {
    if (!names.includes('responses')) return null;
    return (await (await storage.open('responses')).match('/offline'))?.text() ?? null;
  }
  let bucketFile = null;
  if (bucket) {
    const dir = await bucket.getDirectory();
    const file = await dir.getFileHandle('keep');
    bucketFile = await (await file.getFile()).text();
  }
  return { names, bucketFile, response: await read(caches, names), bucketNames,
    bucketResponse: await read(bucket?.caches, bucketNames), adjacent: localStorage.getItem('adjacent') };
}

const server = createServer((req, res) => {
  requests++;
  res.writeHead(200, { 'Content-Type': 'text/html', 'Cache-Control': 'no-store' });
  res.end('<!doctype html><link rel="icon" href="data:,"><title>Offline cache fixture</title><script>' +
    cacheState.toString() + `
    if (parent !== window) {
      const p = new URLSearchParams(location.search);
      cacheState('mixed', p.get('marker'), p.has('seed')).then(
        state => parent.postMessage(state, new URL(document.referrer).origin),
        error => parent.postMessage({error: error.name}, new URL(document.referrer).origin));
    }
  </script>`);
});

function expected(marker) {
  return { names: ['empty', 'responses'], bucketFile: marker, response: marker, bucketNames: ['responses'],
    bucketResponse: 'secondary-' + marker, adjacent: marker };
}

const quotaTable = `(async () => {
  const {QuotaInternalsBrowserProxy} = await import('./quota_internals_browser_proxy.js');
  const {entries} = await QuotaInternalsBrowserProxy.getInstance().retrieveBucketsTable();
  return entries.map(row => ({key: row.storageKey, bucket: row.name}));
})()`;

try {
  await Promise.all([mkdir(regular), mkdir(named)]);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const origin = host => 'http://' + host + '.localhost:' + server.address().port;
  const [site, a, b, empty, responses, adjacent, privateOnly, namedOnly] =
    ['app', 'a', 'b', 'empty', 'responses', 'files', 'private', 'named'].map(origin);
  const visit = (cdp, origin, kind, marker, seed = false, context) => inPage(cdp, origin + '/',
    session => evaluate(cdp, session, 'cacheState(' + [kind, marker, seed].map(value => JSON.stringify(value)).join(',') + ')'), context);

  async function embedded(cdp, top, marker, seed = false, context) {
    const url = new URL('/frame', site);
    url.searchParams.set('marker', marker);
    if (seed) url.searchParams.set('seed', '1');
    return inPage(cdp, top + '/', async session => {
      const state = await evaluate(cdp, session, `new Promise(resolve => {
        const frame = document.createElement('iframe');
        frame.src = ${JSON.stringify(url.href)};
        addEventListener('message', e => {
          if (e.source === frame.contentWindow && e.origin === new URL(frame.src).origin) resolve(e.data);
        });
        document.body.append(frame);
      })`);
      const key = await fixtureFrameKey(cdp, url);
      return {key, state};
    }, context);
  }
  const discover = cdp => cdp.send('Target.setDiscoverTargets', {discover: true});
  const inventory = cdp => inPage(cdp, 'chrome://quota-internals/', session => evaluate(cdp, session, quotaTable));
  const cacheUsage = async (cdp, session, origin) => {
    const {usageBreakdown} = await cdp.send('Storage.getUsageAndQuota', {origin}, session);
    const bytes = usageBreakdown.find(row => row.storageType === 'cache_storage')?.usage;
    assert.ok(Number.isSafeInteger(bytes) && bytes >= 0);
    return bytes;
  };

  // A second persistent CEF data directory represents an independent named-profile control.
  await withBrowser(executable, named, async cdp => {
    await discover(cdp);
    assert.deepEqual((await embedded(cdp, a, 'named', true)).state, expected('named'));
    await visit(cdp, namedOnly, 'mixed', 'named-only', true);
  });
  let selected, sibling;
  await withBrowser(executable, regular, async cdp => {
    await discover(cdp);
    const first = await embedded(cdp, a, 'a', true);
    const second = await embedded(cdp, b, 'b', true);
    assert.deepEqual(first.state, expected('a'));
    assert.deepEqual(second.state, expected('b'));
    selected = first.key;
    sibling = second.key;
    assert.equal(new Set([site + '/', selected, sibling]).size, 3);
    assert.equal((await visit(cdp, responses, 'responses', 'cache-only', true)).response, 'cache-only');
    assert.deepEqual((await visit(cdp, empty, 'empty', '', true)).names, ['empty']);
    await visit(cdp, adjacent, 'adjacent', '', true);
  });
  await withBrowser(executable, regular, async cdp => {
    const before = requests;
    const rows = await inventory(cdp);
    assert.ok(rows.some(row => row.key === selected) && rows.some(row => row.key === sibling));
    assert.ok(!rows.some(row => row.key === site + '/'));
    const embeddedOnlyBytes = await inPage(cdp, 'about:blank', session => cacheUsage(cdp, session, site));
    assert.equal(embeddedOnlyBytes, 0, 'Requalify quota attribution for embedded caches');
    assert.equal(requests, before);
    assert.deepEqual(await visit(cdp, site, 'mixed', 'first', true), expected('first'));
  });
  await withBrowser(executable, regular, async cdp => {
    await discover(cdp);
    const {browserContextId} = await cdp.send('Target.createBrowserContext', {disposeOnDetach: true});
    try {
      await visit(cdp, privateOnly, 'mixed', 'private-only', true, browserContextId);
      assert.deepEqual((await embedded(cdp, a, 'private', true, browserContextId)).state, expected('private'));
      const before = requests;
      const rows = await inventory(cdp);
      for (const key of [site + '/', selected, sibling]) {
        assert.deepEqual(rows.filter(row => row.key === key).map(row => row.bucket).sort(), ['_default', 'secondary']);
      }
      for (const origin of [empty, responses, adjacent]) assert.ok(rows.some(row => row.key === origin + '/'));
      for (const origin of [privateOnly, namedOnly]) assert.ok(!rows.some(row => row.key === origin + '/'));
      await inPage(cdp, 'about:blank', async session => {
        const firstBytes = await cacheUsage(cdp, session, site);
        const emptyBytes = await cacheUsage(cdp, session, empty);
        const responseBytes = await cacheUsage(cdp, session, responses);
        const adjacentBytes = await cacheUsage(cdp, session, adjacent);
        console.log('Cold quota Cache Storage bytes: mixed=' + firstBytes + ', empty named cache=' + emptyBytes +
          ', response-only=' + responseBytes + ', file-only=' + adjacentBytes);
        assert.ok(firstBytes > 0 && responseBytes > 0);
        assert.equal(emptyBytes, 0, 'Requalify empty-cache usage');
        assert.equal(adjacentBytes, 0);
        // Changes in upstream discovery should reopen qualification for the product control.
        for (const params of [{storageKey: site + '/'}, {storageKey: empty + '/'}, {storageKey: selected},
          {storageBucket: {storageKey: selected, name: 'secondary'}}]) {
          await assert.rejects(cdp.send('CacheStorage.requestCacheNames', params, session),
            /No document for given frame found|No frame found for given storage key/);
        }
        await cdp.send('Storage.clearDataForStorageKey', {storageKey: selected, storageTypes: 'cache_storage'}, session);
        assert.equal(await cacheUsage(cdp, session, site), firstBytes, 'First-party cache usage changed');
      });
      assert.equal(requests, before, 'Cold discovery or removal contacted a fixture origin');
      assert.deepEqual((await embedded(cdp, a, 'private', false, browserContextId)).state, expected('private'));
    } finally {
      await cdp.send('Target.disposeBrowserContext', {browserContextId});
    }
  });
  await withBrowser(executable, regular, async cdp => {
    await discover(cdp);
    const cleared = (await embedded(cdp, a, 'a')).state;
    console.log('Selected default caches after restart: ' + cleared.names.length +
      ', named-bucket caches: ' + cleared.bucketNames.length);
    assert.deepEqual(cleared, { names: [], bucketFile: 'a', response: null, bucketNames: [], bucketResponse: null, adjacent: 'a' });
    assert.deepEqual((await embedded(cdp, b, 'b')).state, expected('b'));
    assert.deepEqual(await visit(cdp, site, 'mixed', 'first'), expected('first'));
    assert.equal((await visit(cdp, responses, 'responses', 'cache-only')).response, 'cache-only');
    assert.deepEqual((await visit(cdp, empty, 'empty', '')).names, ['empty']);
  });
  await withBrowser(executable, named, async cdp => {
    await discover(cdp);
    assert.deepEqual((await embedded(cdp, a, 'named')).state, expected('named'));
    assert.deepEqual(await visit(cdp, namedOnly, 'mixed', 'named-only'), expected('named-only'));
  });
  console.log('PASS closed cache metadata limits, category removal, bucket boundaries, isolation and restart');
} finally {
  server.close();
  await rm(root, {recursive: true, force: true, maxRetries: 3});
}
