// SPDX-License-Identifier: MPL-2.0
// The test policy provider is an experiment. It is never a release policy source.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { constants } from 'node:fs';
import { access, mkdir, open, readdir, readFile, realpath, rename, unlink, writeFile } from 'node:fs/promises';
import { basename, dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { protocol } from '../cef-pipe.mjs';

const [executable, metadataPath, profileName, mode] = process.argv.slice(2);
assert(['A', 'B'].includes(profileName) && ['deny', 'allow-http', 'off'].includes(mode),
  'Pass the study executable, generated study.json, A or B, and deny, allow-http or off');
await access(executable, constants.X_OK);
const directory = dirname(await realpath(metadataPath));
assert(basename(directory).startsWith('sight-consent-') && basename(metadataPath) === 'study.json');
const { id, urls, tlsPin } = JSON.parse(await readFile(metadataPath, 'utf8'));
assert.match(id, /^[a-p]{32}$/);
assert.match(tlsPin, /^[A-Za-z0-9+/]{43}=$/);
assert.equal(urls.length, 4);
const sites = urls.map(value => new URL(value));
assert.deepEqual(sites.map(site => site.protocol + '//' + site.hostname),
  ['http://127.0.0.1', 'http://localhost', 'http://sub.localhost', 'https://localhost']);
for (const site of sites) {
  assert.match(site.pathname, /^\/sight-consent-[a-f0-9]{16}$/);
  assert(site.pathname === sites[0].pathname && site.port && !site.username && !site.password);
}

const root = join(directory, 'profile-' + profileName);
await mkdir(root, { recursive: true, mode: 0o700 });
// A separate launcher lock also protects the pre-start Local State write.
const lock = join(root, 'grant-study.lock');
const exclusive = await open(lock, 'wx');
try {
  if (mode !== 'off') {
    const file = join(root, 'Local State');
    let state = {};
    try { state = JSON.parse(await readFile(file, 'utf8')); }
    catch (error) { if (error.code !== 'ENOENT') throw error; }
    const rules = {
      '*': { installation_mode: 'blocked', runtime_blocked_hosts: ['*://*'] },
      [id]: {
        installation_mode: 'allowed', runtime_blocked_hosts: ['*://*'],
        runtime_allowed_hosts: mode === 'allow-http' ? ['http://localhost'] : [],
      },
    };
    state.local_test_policies_for_next_startup = JSON.stringify([
      { name: 'ExtensionSettings', level: 1, scope: 1, source: 2, value: rules },
    ]);
    await writeFile(file + '.new', JSON.stringify(state), { mode: 0o600 });
    await rename(file + '.new', file);
  }
  await run();
} finally {
  await exclusive.close();
  await unlink(lock);
}

async function run() {
  const browser = spawn(resolve(executable), [
    '--remote-debugging-pipe', '--use-mock-keychain', '--enable-features=ExtensionInstallSiteAccessOptions',
    '--ignore-certificate-errors-spki-list=' + tlsPin,
  ], {
    cwd: root, stdio: ['pipe', 'ignore', 'inherit', 'pipe', 'pipe'],
    env: { ...process.env, SIGHT_STUDY_ROOT: root, SIGHT_SYNTHETIC_POLICY_TEST: mode === 'off' ? '0' : '1' },
  });
  const closed = once(browser, 'close');
  const cdp = protocol(browser);
  const targets = async () => (await cdp.send('Target.getTargets')).targetInfos;
  async function waitFor(read, label) {
    const end = Date.now() + 12000;
    do {
      const value = await read();
      if (value) return value;
      await delay(100);
    } while (Date.now() < end);
    throw Error('Timed out waiting for ' + label);
  }
  const findPage = url => waitFor(async () => (await targets()).find(t => t.type === 'page' && t.url === url), url);
  const attach = async targetId => (await cdp.send('Target.attachToTarget', { targetId, flatten: true })).sessionId;
  const makeTab = async url => attach((await cdp.send('Target.createTarget', { url })).targetId);
  async function evaluate(session, expression) {
    const { result, exceptionDetails } = await cdp.send('Runtime.evaluate',
      { expression, returnByValue: true, awaitPromise: true }, session);
    if (exceptionDetails) throw Error('Evaluation failed inside the synthetic fixture');
    return result.value;
  }
  const ready = (session, url) => waitFor(() => evaluate(session,
    "document.readyState === 'complete' && document.title === 'Sight consent fixture' && location.href === " +
    JSON.stringify(url)), 'fixture document');

  let input;
  try {
    const regular = await findPage('about:blank#sight-regular');
    let ephemeral = await findPage('about:blank#sight-private');
    assert.notEqual(regular.browserContextId, ephemeral.browserContextId);
    let privateTab = await attach(ephemeral.targetId);
    const pages = [];
    for (const url of urls) {
      const session = await makeTab(url);
      await ready(session, url);
      assert.equal((await findPage(url)).browserContextId, regular.browserContextId);
      pages.push(session);
    }
    await cdp.send('Page.navigate', { url: urls[1] }, privateTab);
    await ready(privateTab, urls[1]);
    assert(await evaluate(pages[3], 'isSecureContext'));
    const management = await attach(regular.targetId);
    await cdp.send('Page.navigate', { url: 'chrome://extensions/' }, management);

    async function checkMarkers(version, allowPrivate = false) {
      if (mode !== 'off') {
        const report = await makeTab('chrome-extension://' + id + '/report.html');
        await waitFor(() => evaluate(report, 'Boolean(globalThis.chrome?.runtime?.id)'), 'active extension options');
        assert.deepEqual(await evaluate(report, '[chrome.runtime.id, chrome.runtime.getManifest().version]'), [id, version]);
      }
      for (const [index, session] of [...pages, privateTab].entries()) {
        const url = urls[index] ?? urls[1];
        await evaluate(session, 'window.sightPreviousDocument = true');
        await cdp.send('Page.reload', { ignoreCache: true }, session);
        await waitFor(() => evaluate(session, '!window.sightPreviousDocument'), 'fresh navigation');
        await ready(session, url);
        const expected = mode === 'allow-http' && (index === 1 || (allowPrivate && index === 4));
        assert.equal(await evaluate(session, 'document.documentElement.dataset.sightFixture || null'),
          expected ? version : null, 'Unexpected content script on ' + (index === 4 ? 'private localhost' : url));
      }
    }
    async function checkWorker(version) {
      const session = await makeTab('chrome-extension://' + id + '/report.html');
      const observation = await waitFor(async () => {
        const value = await evaluate(session, "document.querySelector('pre')?.textContent");
        if (!value?.trim().startsWith('{')) return;
        const result = JSON.parse(value);
        return result.version === version && result;
      }, 'signed package version ' + version);
      assert.equal(observation.reason, version === '1' ? 'install' : 'update');
      const wanted = sites.map(site => site.protocol + '//' + site.hostname).sort();
      assert.deepEqual(observation.attempts.map(a => a.scheme + '//' + a.host).sort(), wanted);
      for (const attempt of observation.attempts) {
        assert.equal(attempt.granted, true, 'Choose the explicit all-sites control in the synthetic package sheet');
        const allowed = mode === 'allow-http' && attempt.scheme === 'http:' && attempt.host === 'localhost';
        assert.equal(attempt.result, allowed ? 'ran' : 'rejected');
      }
      await checkMarkers(version);
    }
    async function checkCrash() {
      assert.equal(mode, 'deny', 'Use the installed profile with its HTTP grant revoked');
      const session = pages[1];
      await cdp.send('Inspector.enable', {}, session);
      void cdp.send('Page.crash', {}, session).catch(() => {});
      await waitFor(() => cdp.crashed(session), 'actual renderer crash');
      await cdp.send('Page.reload', {}, session);
      await ready(session, urls[1]);
      assert.deepEqual(await evaluate(session,
        '[document.documentElement.dataset.sightFixture || null, document.documentElement.dataset.installProbe || null]'),
        [null, null], 'Extension ran on the first recovered document');
      await checkMarkers('2');
    }
    async function checkDisabled() {
      assert.equal(mode, 'off');
      const packages = join(root, 'Default', 'Extensions', id);
      const versions = await Promise.all((await readdir(packages, { withFileTypes: true }))
        .filter(entry => entry.isDirectory())
        .map(async entry => JSON.parse(await readFile(join(packages, entry.name, 'manifest.json'), 'utf8')).version));
      assert(versions.includes('2'), 'Enroll and exercise the signed v2 before testing disabled startup');
      const report = await makeTab('chrome-extension://' + id + '/report.html');
      await waitFor(() => evaluate(report, "document.readyState === 'complete' && document.documentURI.startsWith('chrome-error:')"),
        'unavailable extension page');
      assert(!(await targets()).some(t => t.type === 'service_worker' && t.url.startsWith('chrome-extension://' + id + '/')));
      await checkMarkers('2');
    }
    async function resetPrivate() {
      const read = "[localStorage.getItem('probe'), document.cookie]";
      await evaluate(pages[1], "localStorage.setItem('probe','regular'); document.cookie='study=regular; path=/'");
      await evaluate(privateTab, "localStorage.setItem('probe','private'); document.cookie='study=private; path=/'");
      assert.deepEqual(await evaluate(privateTab, read), ['private', 'study=private']);
      const old = ephemeral;
      await cdp.send('Target.closeTarget', { targetId: old.targetId });
      await waitFor(async () => !(await targets()).some(t => t.targetId === old.targetId), 'previous private page to close');
      browser.stdin.write('new-private\n');
      ephemeral = await findPage('about:blank#sight-private');
      assert.notEqual(ephemeral.browserContextId, old.browserContextId);
      assert.notEqual(ephemeral.browserContextId, regular.browserContextId);
      privateTab = await attach(ephemeral.targetId);
      await cdp.send('Page.navigate', { url: urls[1] }, privateTab);
      await ready(privateTab, urls[1]);
      assert.deepEqual(await evaluate(privateTab, read), [null, '']);
      assert.deepEqual(await evaluate(pages[1], read), ['regular', 'study=regular']);
    }
    await cdp.send('Target.activateTarget', { targetId: regular.targetId });
    console.log('Ready. Commands: prepare-install, install, update, pages-v1, pages-v2, settings, private-setting-v2, private-reset, crash, disabled, quit.');
    input = createInterface({ input: process.stdin });
    for await (const command of input) {
      switch (command) {
        case 'quit': return;
        case 'prepare-install':
          await cdp.send('Target.activateTarget', { targetId: regular.targetId });
          await waitFor(() => evaluate(management, `(() => {
            const toggle = document.querySelector('extensions-manager')?.shadowRoot
              ?.querySelector('extensions-toolbar')?.shadowRoot?.querySelector('#devMode');
            if (!toggle) return false;
            if (!toggle.checked) toggle.click();
            return true;
          })()`), 'developer-mode control in the disposable profile');
          break;
        case 'settings': {
          const { targetId } = await cdp.send('Target.createTarget', { url: 'chrome://extensions/?id=' + id });
          await cdp.send('Target.activateTarget', { targetId });
          break;
        }
        case 'crash': await checkCrash(); break;
        case 'disabled': await checkDisabled(); break;
        case 'install': await checkWorker('1'); break;
        case 'update': await checkWorker('2'); break;
        case 'pages-v1': await checkMarkers('1'); break;
        case 'pages-v2': await checkMarkers('2'); break;
        case 'private-setting-v2':
          assert.equal(mode, 'allow-http');
          await checkMarkers('2', true);
          break;
        case 'private-reset': await resetPrivate(); break;
        default: throw Error('Unknown study command');
      }
      console.log(command + ' passed');
    }
  } finally {
    input?.close();
    process.stdin.pause();
    process.stdin.unref?.();
    try {
      for (const target of (await targets()).filter(t => t.type === 'page')) {
        await cdp.send('Target.closeTarget', { targetId: target.targetId });
      }
    } finally {
      browser.stdin.end();
      const timeout = setTimeout(() => browser.kill('SIGKILL'), 5000);
      try {
        const [code, signal] = await closed;
        assert.equal(code, 0, 'Native study host failed to exit cleanly: ' + signal);
      } finally { clearTimeout(timeout); }
    }
  }
}
