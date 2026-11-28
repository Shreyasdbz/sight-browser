// SPDX-License-Identifier: MPL-2.0
// Interactive install and grant controls stay in Chromium's own windows.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { constants } from 'node:fs';
import { access } from 'node:fs/promises';
import { resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { protocol } from './cef-pipe.mjs';

const [executable, directory, printedURL] = process.argv.slice(2);
if (!directory || !printedURL) throw Error('Pass cefclient, a disposable profile directory and the first printed fixture URL');
const start = new URL(printedURL);
assert(start.origin === 'http://127.0.0.1:' + start.port && start.port && /^\/sight-consent-[a-f0-9]{16}$/.test(start.pathname));
const hosts = ['127.0.0.1', 'localhost', 'sub.localhost'];
const profile = resolve(directory);
await access(resolve(executable), constants.X_OK);
await access(profile, constants.W_OK);
const browser = spawn(resolve(executable), [
  '--enable-features=ExtensionInstallSiteAccessOptions', '--use-mock-keychain', '--remote-debugging-pipe',
  '--cache-path=' + profile, '--user-data-dir=' + profile, '--url=about:blank',
], { cwd: profile, stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'] });
const closed = once(browser, 'close');
const cdp = protocol(browser);
const marker = 'document.documentElement.dataset.sightFixture || null';
const readStorage = "[localStorage.getItem('consent-check'), document.cookie.split('; ').find(c => c.startsWith('consent_check=')) || '']";
const pages = new Map();

async function evaluate(session, expression) {
  const { result, exceptionDetails } = await cdp.send('Runtime.evaluate', { expression, returnByValue: true }, session);
  if (exceptionDetails) throw Error('Fixture evaluation failed');
  return result.value;
}

async function ready(session, url) {
  const end = Date.now() + 10000;
  while (Date.now() < end) {
    if (await evaluate(session, "document.readyState === 'complete' && document.title === 'Sight consent fixture' && location.href === " + JSON.stringify(url))) return;
    await delay(100);
  }
  throw Error('Synthetic page failed to load');
}

async function open(host, browserContextId) {
  const url = new URL(start);
  url.hostname = host;
  const { targetId } = await cdp.send('Target.createTarget', { url: url.href, ...(browserContextId && { browserContextId }) });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  await ready(sessionId, url.href);
  return sessionId;
}

async function withPrivate(check) {
  const { browserContextId } = await cdp.send('Target.createBrowserContext', { disposeOnDetach: true });
  try {
    await check(await open('localhost', browserContextId));
  } finally {
    await cdp.send('Target.disposeBrowserContext', { browserContextId });
  }
}

async function assertSites(granted) {
  for (const [host, session] of pages) {
    const value = await evaluate(session, marker);
    if (granted && host === 'localhost') assert.match(value ?? '', /^[12]$/, 'Grant localhost and reload before running private');
    else assert.equal(value, null, 'Unexpected content script on ' + host);
  }
}

async function checkPrivate() {
  await assertSites(true);
  const regular = pages.get('localhost');
  async function writeAndRead(session, value) {
    await evaluate(session, "localStorage.setItem('consent-check'," + JSON.stringify(value) +
      "); document.cookie='consent_check=" + value + "; path=/'");
    assert.deepEqual(await evaluate(session, readStorage), [value, 'consent_check=' + value]);
  }
  await writeAndRead(regular, 'regular');
  await withPrivate(async tab => {
    assert.deepEqual(await evaluate(tab, readStorage), [null, '']);
    assert.equal(await evaluate(tab, marker), null);
    await writeAndRead(tab, 'private');
  });
  await withPrivate(async tab => {
    assert.deepEqual(await evaluate(tab, readStorage), [null, '']);
    assert.equal(await evaluate(tab, marker), null);
  });
  assert.deepEqual(await evaluate(regular, readStorage), ['regular', 'consent_check=regular']);
}

async function checkCrash() {
  await assertSites(false);
  const regular = pages.get('localhost');
  await cdp.send('Inspector.enable', {}, regular);
  void cdp.send('Page.crash', {}, regular).catch(() => {});
  const end = Date.now() + 10000;
  while (!cdp.crashed(regular) && Date.now() < end) await delay(100);
  assert(cdp.crashed(regular), 'Renderer failed to emit targetCrashed');
  await cdp.send('Page.reload', {}, regular);
  const url = new URL(start);
  url.hostname = 'localhost';
  await ready(regular, url.href);
  await assertSites(false);
}

try {
  for (const host of hosts) pages.set(host, await open(host));
  await cdp.send('Target.createTarget', { url: 'chrome://extensions/' });
  console.log('Use the open Extensions page for install and grants. Commands: private, crash, quit.');
  for await (const command of createInterface({ input: process.stdin })) {
    if (command === 'quit') break;
    if (command === 'private') await checkPrivate();
    else if (command === 'crash') await checkCrash();
    else throw Error('Unknown command');
    console.log(command + ' passed');
  }
} finally {
  process.stdin.pause();
  process.stdin.unref?.();
  await cdp.send('Browser.close').catch(() => {});
  const deadline = setTimeout(() => browser.kill('SIGKILL'), 5000);
  try { await closed; } finally { clearTimeout(deadline); }
}
