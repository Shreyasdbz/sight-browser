// SPDX-License-Identifier: MPL-2.0
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { protocol } from './cef-pipe.mjs';

const host = resolve(process.argv[2] ?? '');
assert.equal(basename(host), 'SightGrantStudy', 'Pass the built SightGrantStudy executable');
const run = await mkdtemp(join(tmpdir(), 'sight-screen-pdf-'));
try {
  const profile = join(run, 'profile');
  await mkdir(profile, { mode: 0o700 });
  const browser = spawn(host, ['--remote-debugging-pipe', '--disable-background-networking'], {
    stdio: ['pipe', 'ignore', 'inherit', 'pipe', 'pipe'],
    env: { ...process.env, SIGHT_STUDY_ROOT: profile, SIGHT_STUDY_ALLOY: '1', SIGHT_SYNTHETIC_POLICY_TEST: '0' },
  });
  const closed = once(browser, 'close');
  const cdp = protocol(browser);
  let target;
  try {
    const version = await cdp.send('Browser.getVersion');
    console.log(version.product);
    await waitFor(async () => {
      const { targetInfos } = await cdp.send('Target.getTargets');
      target = targetInfos.find(t => t.type === 'page' && t.url === 'about:blank#sight-regular');
      return target;
    });
    const { sessionId } = await cdp.send('Target.attachToTarget', { targetId: target.targetId, flatten: true });
    const send = (method, params) => cdp.send(method, params, sessionId);
    for (const page of ['short', 'long', 'paper', 'break']) {
      const url = new URL('../fixtures/print.html', import.meta.url);
      url.search = page + '&columns';
      await send('Page.navigate', { url: url.href });
      await waitFor(async () => {
        const { result } = await send('Runtime.evaluate', {
          expression: 'location.href === ' + JSON.stringify(url.href) +
            ' && document.readyState === "complete" && document.querySelector(".wide")?.checkVisibility()',
        });
        return result.value;
      });
      const { cssContentSize, cssLayoutViewport } = await send('Page.getLayoutMetrics');
      assert.equal(cssLayoutViewport.clientWidth, 1280);
      assert.equal(cssLayoutViewport.clientHeight, 840);
      for (const mode of ['default', 'sized', 'screen']) {
        const paper = mode === 'default' ? {} : {
          paperWidth: cssContentSize.width / 96, paperHeight: cssContentSize.height / 96,
          marginTop: 0, marginRight: 0, marginBottom: 0, marginLeft: 0,
        };
        await send('Emulation.setEmulatedMedia', { media: mode === 'screen' ? 'screen' : '' });
        const { data } = await send('Page.printToPDF', { ...paper, printBackground: true });
        await writeFile(join(run, page + '-' + mode + '.pdf'), Buffer.from(data, 'base64'), { flag: 'wx' });
      }
      await send('Emulation.setEmulatedMedia', { media: '' });
    }
  } finally {
    browser.stdin.end();
    const deadline = setTimeout(() => browser.kill('SIGKILL'), 5000);
    try {
      const [code, signal] = await closed;
      assert.equal(code, 0, 'Fixture host failed to shut down cleanly: ' + signal);
    } finally {
      clearTimeout(deadline);
    }
  }
  const verifier = fileURLToPath(new URL('inspect-screen-pdf.swift', import.meta.url));
  const check = spawnSync('xcrun', ['swift', verifier, run], { stdio: 'inherit' });
  process.exitCode = check.status ?? 1;
} finally {
  await rm(run, { recursive: true, force: true });
}

async function waitFor(check) {
  const deadline = Date.now() + 10000;
  do {
    if (await check()) return;
    await delay(80);
  } while (Date.now() < deadline);
  throw new Error('Timed out waiting for the synthetic page');
}
