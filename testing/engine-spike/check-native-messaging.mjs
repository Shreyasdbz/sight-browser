// SPDX-License-Identifier: MPL-2.0
// Qualify native host discovery using only generated extensions and a fixed echo fixture.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash, generateKeyPairSync } from 'node:crypto';
import { once } from 'node:events';
import { constants } from 'node:fs';
import { access, chmod, copyFile, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { protocol } from './cef-pipe.mjs';

const executable = resolve(process.argv[2] ?? '');
if (!process.argv[2]) throw Error('Pass the path to the arm64 cefclient executable');
await access(executable, constants.X_OK);
const name = 'org.sightbrowser.fixture';
const root = await mkdtemp(join(tmpdir(), 'sight-native-messaging-'));

async function extension(role) {
  const path = join(root, role);
  await mkdir(path);
  const { publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  const key = publicKey.export({ format: 'der', type: 'spki' });
  const digest = createHash('sha256').update(key).digest('hex').slice(0, 32);
  const id = Array.from(digest, digit => String.fromCharCode(97 + parseInt(digit, 16))).join('');
  await writeFile(join(path, 'manifest.json'), JSON.stringify({
    manifest_version: 3, name: 'Sight ' + role, version: '1',
    key: key.toString('base64'), permissions: ['nativeMessaging'], options_page: 'probe.html',
  }));
  await writeFile(join(path, 'probe.html'), '<title>Sight messaging fixture</title>');
  return { path, id };
}

async function open(cdp, id) {
  const { targetId } = await cdp.send('Target.createTarget', { url: 'chrome-extension://' + id + '/probe.html' });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  const deadline = Date.now() + 10000;
  while (Date.now() < deadline) {
    const { result } = await cdp.send('Runtime.evaluate', {
      expression: "document.title === 'Sight messaging fixture' && !!chrome.runtime",
    }, sessionId);
    if (result.value) return sessionId;
    await delay(100);
  }
  throw Error('Generated fixture failed to load');
}

async function ping(cdp, sessionId) {
  const { result, exceptionDetails } = await cdp.send('Runtime.evaluate', {
    expression: `new Promise(resolve => {
      const port = chrome.runtime.connectNative(${JSON.stringify(name)});
      port.onMessage.addListener(reply => resolve(reply.fixture));
      port.onDisconnect.addListener(() => resolve(chrome.runtime.lastError?.message ?? 'closed'));
      port.postMessage({ fixture: 'ping' });
    })`, awaitPromise: true, returnByValue: true,
  }, sessionId);
  assert(!exceptionDetails, 'Native messaging fixture failed');
  return result.value;
}

try {
  const data = join(root, 'user');
  const manifests = join(data, 'NativeMessagingHosts');
  await mkdir(manifests, { recursive: true });
  const allowed = await extension('allowed');
  const other = await extension('other');
  const host = join(root, 'echo.py');
  await copyFile(new URL('native-echo-fixture.py', import.meta.url), host);
  await chmod(host, 0o700);
  const browser = spawn(executable, [
    '--user-data-dir=' + data, '--cache-path=' + data, '--use-mock-keychain', '--remote-debugging-pipe',
    '--load-extension=' + [allowed.path, other.path].join(','), '--url=about:blank',
  ], { cwd: root, stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'] });
  const closed = once(browser, 'close');
  const cdp = protocol(browser);
  try {
    const { product } = await cdp.send('Browser.getVersion');
    const first = await open(cdp, allowed.id);
    const second = await open(cdp, other.id);
    assert.match(await ping(cdp, first), /not found/i);
    await writeFile(join(manifests, name + '.json'), JSON.stringify({
      name, type: 'stdio', path: host, description: 'Sight echo fixture',
      allowed_origins: ['chrome-extension://' + allowed.id + '/'],
    }));
    assert.equal(await ping(cdp, first), 'pong');
    assert.match(await ping(cdp, second), /forbidden/i);
    assert.equal(await readFile(join(root, 'launches'), 'utf8'), '1');
    console.log(product + ' passed missing host, allowed origin, denied origin and single-launch checks.');
  } finally {
    await cdp.send('Browser.close').catch(() => {});
    const deadline = setTimeout(() => browser.kill('SIGKILL'), 5000);
    try { await closed; } finally { clearTimeout(deadline); }
  }
} finally {
  await rm(root, { recursive: true, force: true, maxRetries: 3 });
}
