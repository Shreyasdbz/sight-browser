// SPDX-License-Identifier: MPL-2.0
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { realpath } from 'node:fs/promises';
import { basename, dirname, join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { protocol } from './cef-pipe.mjs';

export async function sampleExecutable(path) {
  if (!path) throw new Error('Pass cefclient.app/Contents/MacOS/cefclient');
  const executable = await realpath(path);
  assert.equal(basename(executable), 'cefclient');
  const info = join(dirname(executable), '..', 'Info.plist');
  const bundleID = execFileSync('/usr/bin/plutil', ['-extract', 'CFBundleIdentifier', 'raw', info], { encoding: 'utf8' });
  assert.equal(bundleID.trim(), 'org.cef.cefclient', 'Use the CEF sample application');
  return executable;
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

export async function evaluate(cdp, session, expression) {
  const { result, exceptionDetails } = await cdp.send('Runtime.evaluate', {
    expression, returnByValue: true, awaitPromise: true,
  }, session);
  if (exceptionDetails) throw new Error('Fixture evaluation failed: ' + exceptionDetails.text);
  return result.value;
}

export async function inPage(cdp, url, run, browserContextId) {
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

export async function fixtureFrameKey(cdp, url) {
  const child = await until(async () => (await cdp.send('Target.getTargets')).targetInfos
    .find(target => target.type === 'iframe' && target.url === url.href), 'Missing fixture iframe');
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId: child.targetId, flatten: true });
  const { frameTree } = await cdp.send('Page.getFrameTree', {}, sessionId);
  const { storageKey } = await cdp.send('Storage.getStorageKeyForFrame', { frameId: frameTree.frame.id }, sessionId);
  return storageKey;
}

export async function withBrowser(executable, profile, run) {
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
