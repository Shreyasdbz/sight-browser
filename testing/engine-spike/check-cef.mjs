// SPDX-License-Identifier: MPL-2.0
// Run with Node 22+ and the path to an extracted macosarm64 cefclient executable.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { access, mkdtemp, readFile, rm } from 'node:fs/promises';
import { constants } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';

const executable = process.argv[2];
if (!executable) throw new Error('Pass the path to cefclient.app/Contents/MacOS/cefclient');

await access(resolve(executable), constants.X_OK);

const pages = new Map();
for (const page of ['index.html', 'second.html']) {
  pages.set('/' + page, await readFile(new URL('../fixtures/' + page, import.meta.url)));
}
const fixture = createServer((request, response) => {
  const page = pages.get(request.url);
  response.writeHead(page ? 200 : 404, { 'Content-Type': 'text/html', 'Cache-Control': 'no-store' });
  response.end(page);
});

const profile = await mkdtemp(join(tmpdir(), 'sight-cef-'));
try {
  fixture.listen(0, '127.0.0.1');
  await once(fixture, 'listening');
  const start = 'http://127.0.0.1:' + fixture.address().port + '/index.html';
  const browser = spawn(resolve(executable), [
    '--remote-debugging-pipe', '--cache-path=' + profile, '--user-data-dir=' + profile, '--url=' + start,
  ], { cwd: profile, stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'] });
  const closed = once(browser, 'close');
  try {
    await checkBrowser(browser, start);
  } finally {
    if (browser.pid && browser.exitCode === null && browser.signalCode === null) browser.kill();
    const deadline = setTimeout(() => browser.kill('SIGKILL'), 5000);
    try { await closed; } finally { clearTimeout(deadline); }
  }
} finally {
  fixture.close();
  await rm(profile, { recursive: true, force: true, maxRetries: 3 });
}

// CDP messages on inherited pipes end in NUL. No debugging socket is exposed.
function protocol(browser) {
  const pending = new Map();
  let nextID = 0;
  let buffer = '';
  let crashedSession;
  const disconnected = () => {
    for (const reply of pending.values()) reply({ error: { message: 'CEF debugging pipe closed' } });
  };
  browser.stdio[3].on('error', disconnected);
  browser.stdio[4].on('end', disconnected);
  browser.stdio[4].setEncoding('utf8');
  browser.stdio[4].on('data', chunk => {
    buffer += chunk;
    let end;
    while ((end = buffer.indexOf('\0')) >= 0) {
      const message = JSON.parse(buffer.slice(0, end));
      buffer = buffer.slice(end + 1);
      if (message.method === 'Inspector.targetCrashed') crashedSession = message.sessionId;
      pending.get(message.id)?.(message);
    }
  });
  return {
    crashed: session => crashedSession === session,
    send(method, params = {}, sessionId) {
      const id = ++nextID;
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          pending.delete(id);
          reject(new Error('Timed out waiting for ' + method));
        }, 10000);
        pending.set(id, message => {
          clearTimeout(timer);
          pending.delete(id);
          if (message.error) reject(new Error(method + ': ' + message.error.message));
          else resolve(message.result);
        });
        browser.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + '\0');
      });
    },
  };
}

async function waitFor(check, label) {
  const deadline = Date.now() + 12000;
  do {
    const result = await check();
    if (result) return result;
    await delay(80);
  } while (Date.now() < deadline);
  throw new Error('Timed out waiting for ' + label);
}

async function checkBrowser(browser, start) {
  const cdp = protocol(browser);
  const { product } = await cdp.send('Browser.getVersion');
  async function attach(targetId) {
    return (await cdp.send('Target.attachToTarget', { targetId, flatten: true })).sessionId;
  }
  async function evaluate(session, expression) {
    const { result, exceptionDetails } = await cdp.send('Runtime.evaluate', {
      expression, returnByValue: true,
    }, session);
    if (exceptionDetails) throw new Error('Synthetic fixture script failed');
    return result.value;
  }
  const target = await waitFor(async () => {
    const { targetInfos } = await cdp.send('Target.getTargets');
    return targetInfos.find(target => target.type === 'page' && target.url === start);
  }, 'initial tab');
  const regular = await attach(target.targetId);
  const read = "[localStorage.getItem('sample'), document.cookie]";
  function write(value) {
    return `localStorage.setItem('sample', ${JSON.stringify(value)});
            document.cookie = ${JSON.stringify('sample=' + value + ';path=/')}`;
  }
  const ready = session => waitFor(() => evaluate(session,
    "document.readyState === 'complete' && document.title === 'First Fixture'"), 'first page');
  await ready(regular);
  await evaluate(regular, write('regular'));
  await evaluate(regular, "document.querySelector('a').click()");
  await waitFor(() => evaluate(regular, "document.title === 'Second Fixture'"), 'second page');
  await evaluate(regular, 'history.back()');
  await ready(regular);

  for (let round = 0; round < 2; round++) {
    const { browserContextId } = await cdp.send('Target.createBrowserContext', { disposeOnDetach: true });
    const { targetId } = await cdp.send('Target.createTarget', { url: start, browserContextId });
    const temporary = await attach(targetId);
    await ready(temporary);
    assert.deepEqual(await evaluate(temporary, read), [null, '']);
    await evaluate(temporary, write('private'));
    assert.deepEqual(await evaluate(temporary, read), ['private', 'sample=private']);
    assert.deepEqual(await evaluate(regular, read), ['regular', 'sample=regular']);
    await cdp.send('Target.disposeBrowserContext', { browserContextId });
    await waitFor(async () => {
      const { browserContextIds } = await cdp.send('Target.getBrowserContexts');
      const { targetInfos } = await cdp.send('Target.getTargets');
      return !browserContextIds.includes(browserContextId) &&
        !targetInfos.some(target => target.targetId === targetId || target.browserContextId === browserContextId);
    }, 'disposed private context and its targets to disappear');
  }
  await cdp.send('Inspector.enable', {}, regular);
  // A deliberately stopped fixture renderer cannot acknowledge its own crash command.
  void cdp.send('Page.crash', {}, regular).catch(() => {});
  await waitFor(() => cdp.crashed(regular), 'fixture renderer termination');
  await cdp.send('Page.reload', {}, regular);
  await ready(regular);
  assert.deepEqual(await evaluate(regular, read), ['regular', 'sample=regular']);
  console.log(product + ' passed navigation, isolated storage, context teardown and renderer reload.');
}
