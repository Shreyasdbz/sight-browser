// SPDX-License-Identifier: MPL-2.0
// Run against the pinned macOS SightGrantStudy bundle. Only synthetic loopback pages enter the graph.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { protocol } from './cef-pipe.mjs';

const executable = resolve(process.argv[2] ?? '');
assert.equal(basename(executable), 'SightGrantStudy', 'Pass the macOS grant study executable');
const fixture = `<!doctype html><title>Audio fixture</title><link rel="icon" href="data:,">
<script>
async function tone(on) {
  if (!window.context) {
    window.context = new AudioContext();
    window.level = context.createGain();
    level.gain.value = 0;
    const source = context.createOscillator();
    source.connect(level).connect(context.destination);
    source.start();
  }
  level.gain.value = on ? 0.025 : 0;
  await context.resume();
  return context.state;
}
</script><audio src="/silence.wav" loop></audio>`;

// One second of 16-bit PCM silence with a valid RIFF header.
const wave = Buffer.alloc(44 + 16000);
wave.write('RIFF'); wave.writeUInt32LE(wave.length - 8, 4); wave.write('WAVEfmt ', 8);
wave.writeUInt32LE(16, 16); wave.writeUInt16LE(1, 20); wave.writeUInt16LE(1, 22);
wave.writeUInt32LE(8000, 24); wave.writeUInt32LE(16000, 28); wave.writeUInt16LE(2, 32);
wave.writeUInt16LE(16, 34); wave.write('data', 36); wave.writeUInt32LE(16000, 40);
const toneWave = Buffer.from(wave);
for (let sample = 0; sample < 8000; sample++) {
  toneWave.writeInt16LE(Math.round(1000 * Math.sin(2 * Math.PI * 220 * sample / 8000)), 44 + 2 * sample);
}
const server = createServer((req, res) => {
  const body = {'/silence.wav': wave, '/tone.wav': toneWave}[req.url] ?? fixture;
  res.writeHead(200, {'Content-Type': Buffer.isBuffer(body) ? 'audio/wav' : 'text/html', 'Cache-Control': 'no-store'});
  res.end(body);
});

async function waitFor(read, reason) {
  const end = performance.now() + 8000;
  do {
    const value = await read();
    if (value) return value;
    await delay(50);
  } while (performance.now() < end);
  throw new Error(reason);
}

async function run(browser, cdp, closeAtEnd) {
  const replies = createInterface({input: browser.stdout});
  async function native(command) {
    const reply = once(replies, 'line', {signal: AbortSignal.timeout(3000)});
    browser.stdin.write(command + '\n');
    const [line] = await reply;
    return line;
  }
  const origin = 'http://127.0.0.1:' + server.address().port;
  const sameURL = origin + '/same';
  const diagnostic = 'chrome://discards/';
  const attach = async targetId => (await cdp.send('Target.attachToTarget', {targetId, flatten: true})).sessionId;
  const targets = async () => (await cdp.send('Target.getTargets')).targetInfos;
  async function evaluate(session, expression) {
    const {result, exceptionDetails} = await cdp.send('Runtime.evaluate', {
      expression, awaitPromise: true, returnByValue: true, userGesture: true,
    }, session);
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
    return result.value;
  }
  async function ready(session, url) {
    await waitFor(() => evaluate(session, 'document.readyState === "complete" && location.href === ' +
      JSON.stringify(url)), 'Page did not finish loading');
  }
  await cdp.send('Target.setDiscoverTargets', {discover: true});
  const subject = await waitFor(async () => (await targets()).find(t => t.url === 'about:blank#sight-regular'),
    'Missing Alloy browser');
  const regular = await attach(subject.targetId);
  const {targetId: readerId} = await cdp.send('Target.createTarget', {url: diagnostic});
  closeAtEnd.push(readerId);
  const reader = await attach(readerId);
  await ready(reader, diagnostic);
  await evaluate(reader, `(async () => {
    const {GraphDump, GraphChangeStreamReceiver} = await import('./discards.mojom-webui.js');
    const pages = new Set();
    const roots = new Map();
    const save = node => {
      if (node.mainFrameUrl === ${JSON.stringify(sameURL)}) pages.add(node.id);
      else pages.delete(node.id);
    };
    const frame = node => {
      if (node.parentFrameId === 0n) roots.set(node.id, {page: node.pageId, process: node.processId});
    };
    const skip = () => {};
    window.receiver = new GraphChangeStreamReceiver({
      pageCreated: save, pageChanged: save, nodeDeleted: id => {pages.delete(id); roots.delete(id);},
      frameCreated: frame, frameChanged: frame, processCreated: skip, processChanged: skip,
      workerCreated: skip, workerChanged: skip, favIconDataAvailable: skip,
    });
    const graph = GraphDump.getRemote();
    graph.subscribeToChanges(receiver.$.bindNewPipeAndPassRemote());
    window.pageForFrame = async nativeId => {
      const matching = [];
      for (const [id, root] of roots) {
        if (!pages.has(root.page)) continue;
        const {nodeDescriptionsJson} = await graph.requestNodeDescriptions([id, root.process]);
        const frame = JSON.parse(nodeDescriptionsJson.get(id)).FrameNodeImpl;
        const process = JSON.parse(nodeDescriptionsJson.get(root.process)).ProcessNodeImpl;
        const identifier = process.render_process_id.toString(16).toUpperCase() + '-' + frame.frame_token;
        if (identifier === nativeId) matching.push(String(root.page));
      }
      return matching;
    };
    window.audioRows = async () => {
      const {nodeDescriptionsJson} = await graph.requestNodeDescriptions([...pages]);
      return [...nodeDescriptionsJson].map(([id, json]) => {
        const page = JSON.parse(json).PageNodeImpl;
        return {id: String(id), audible: page.is_audible, context: page.browser_context_id};
      });
    };
    return true;
  })()`);
  const read = () => evaluate(reader, 'audioRows()');
  const active = new Set();
  async function newNode() {
    // Identify the new graph node by creation order in our controlled experiment. All pages have the same URL.
    const row = await waitFor(async () => {
      const matches = (await read()).filter(row => !active.has(row.id));
      assert.ok(matches.length <= 1, 'Ambiguous synthetic page identity');
      return matches[0];
    }, 'Missing new graph page');
    assert.equal(row.audible, false);
    active.add(row.id);
    return row;
  }
  const waits = [];
  async function expectAudible(...ids) {
    const start = performance.now();
    await waitFor(async () => {
      const rows = await read();
      return rows.length === active.size && rows.every(r => active.has(r.id) && r.audible === ids.includes(r.id));
    }, 'Unexpected audibility in a synthetic tab');
    waits.push(Math.round(performance.now() - start));
  }
  await cdp.send('Page.navigate', {url: sameURL}, regular);
  await ready(regular, sameURL);
  const first = await newNode();
  const {targetId: siblingId} = await cdp.send('Target.createTarget', {url: sameURL});
  closeAtEnd.push(siblingId);
  const sibling = await attach(siblingId);
  await ready(sibling, sameURL);
  const second = await newNode();
  const {browserContextId} = await cdp.send('Target.createBrowserContext', {disposeOnDetach: true});
  try {
    const {targetId: privateId} = await cdp.send('Target.createTarget', {url: sameURL, browserContextId});
    const incognito = await attach(privateId);
    await ready(incognito, sameURL);
    const third = await newNode();
    assert.equal(first.context, second.context);
    assert.ok(first.context && third.context && first.context !== third.context);
    const frame = await native('frame-id');
    assert.match(frame, /^frame=[0-9A-F]+-[0-9A-F]+$/);
    assert.deepEqual(await evaluate(reader, 'pageForFrame(' + JSON.stringify(frame.slice(6)) + ')'), [first.id]);
    console.log('Regular graph reader observed both same-URL regular pages and the separate private context');
    await cdp.send('Target.activateTarget', {targetId: siblingId});
    await evaluate(regular, 'document.querySelector("audio").play()');
    assert.equal(await evaluate(regular, 'tone(false)'), 'running');
    await waitFor(() => evaluate(regular, 'document.querySelector("audio").currentTime > 0.25'), 'PCM did not play');
    for (let i = 0; i < 6; i++) {
      assert.ok((await read()).every(row => row.audible === false), 'Playing silence was marked audible');
      await delay(100);
    }
    await evaluate(regular, `const player = document.querySelector('audio'); player.src = '/tone.wav'; player.play()`);
    await expectAudible(first.id);
    await evaluate(regular, 'player.pause()');
    await expectAudible();
    await evaluate(regular, 'tone(true)');
    await expectAudible(first.id);
    for (const muted of [true, false]) {
      assert.equal(await native(muted ? 'mute' : 'unmute'), 'muted=' + Number(muted));
      await delay(300);
      await expectAudible(first.id);
    }
    await evaluate(sibling, 'tone(true)');
    await expectAudible(first.id, second.id);
    await evaluate(regular, 'tone(false)');
    await expectAudible(second.id);
    await evaluate(incognito, 'tone(true)');
    await expectAudible(second.id, third.id);
    await evaluate(sibling, 'tone(false)');
    await expectAudible(third.id);
    await evaluate(incognito, 'tone(false)');
    await expectAudible();

    const childURL = 'http://a.localhost:' + server.address().port + '/child';
    await evaluate(regular, `const child = document.createElement('iframe'); child.allow = 'autoplay';
      child.src = ${JSON.stringify(childURL)}; document.body.append(child); true`);
    const child = await waitFor(async () => (await targets()).find(t => t.type === 'iframe' && t.url === childURL),
      'Missing cross-site child target');
    const childSession = await attach(child.targetId);
    await ready(childSession, childURL);
    await evaluate(childSession, 'tone(true)');
    await expectAudible(first.id);
    await evaluate(regular, 'child.remove()');
    await expectAudible();

    await evaluate(incognito, 'tone(true)');
    await expectAudible(third.id);
    // Crash only the fixture's private renderer. Keep its browser and replace its document.
    const crash = cdp.send('Page.crash', {}, incognito).catch(() => {});
    await waitFor(() => cdp.crashed(incognito), 'Private fixture renderer did not exit');
    await expectAudible();
    await cdp.send('Page.navigate', {url: sameURL}, incognito);
    await ready(incognito, sameURL);
    await evaluate(incognito, 'tone(true)');
    await expectAudible(third.id);
    await cdp.send('Target.closeTarget', {targetId: privateId});
    active.delete(third.id);
    await expectAudible();
    await crash;
  } finally {
    await cdp.send('Target.disposeBrowserContext', {browserContextId});
  }

  await evaluate(regular, 'context.suspend()');
  await evaluate(sibling, 'context.suspend()');
  const cpu = async () => new Map((await cdp.send('SystemInfo.getProcessInfo')).processInfo.map(p => [p.id, p.cpuTime]));
  async function measure(poll) {
    const before = await cpu();
    const start = performance.now();
    let reads = 0;
    while (performance.now() - start < 2000) {
      if (poll) { await read(); reads++; }
      await delay(100);
    }
    const after = await cpu();
    // Exclude a sample if a helper started or exited during the window.
    if (before.size !== after.size || [...before.keys()].some(id => !after.has(id))) return;
    const cpuMs = Math.round([...after].reduce((sum, [id, seconds]) => sum + seconds - before.get(id), 0) * 1000);
    console.log('Idle two-page sample: ' + reads + ' reads in ' + Math.round(performance.now() - start) +
      ' ms; aggregate process CPU ' + cpuMs + ' ms');
  }
  await delay(1500);
  for (const poll of [false, true, true, false]) await measure(poll);
  console.log('Longest observed transition wait: ' + Math.max(...waits) + ' ms');
}

const profile = await mkdtemp(join(tmpdir(), 'sight-audibility-'));
try {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const browser = spawn(executable, ['--remote-debugging-pipe', '--disable-background-networking'], {
    stdio: ['pipe', 'pipe', 'ignore', 'pipe', 'pipe'],
    env: {...process.env, SIGHT_STUDY_ROOT: profile, SIGHT_STUDY_ALLOY: '1', SIGHT_SYNTHETIC_POLICY_TEST: '0'},
  });
  const closed = once(browser, 'close');
  const cdp = protocol(browser);
  const closeAtEnd = [];
  let success = false;
  try {
    await run(browser, cdp, closeAtEnd);
    success = true;
  } finally {
    await Promise.allSettled(closeAtEnd.map(targetId => cdp.send('Target.closeTarget', {targetId})));
    browser.stdin.end();
    const timer = setTimeout(() => browser.kill('SIGKILL'), 5000);
    try { const [code] = await closed; if (success) assert.equal(code, 0, 'Study host failed to quit'); }
    finally { clearTimeout(timer); }
  }
  console.log('PASS audibility attribution, mute, cross-site frames, privacy scope and renderer lifecycle');
} finally {
  server.close();
  await rm(profile, {recursive: true, force: true});
}
