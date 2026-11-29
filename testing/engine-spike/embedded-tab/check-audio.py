# SPDX-License-Identifier: MPL-2.0
"""Exercise tab output mute through the Chromium study's real sidebar on macOS."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import tempfile
from threading import Event, Thread
from urllib.parse import urlsplit, parse_qs
import uuid
import wave

from check import engine_helpers, until

PAGE = b'''<!doctype html><title>Audio fixture</title><label>Field entry <input aria-label="Field entry"></label>
<audio src="/silence.wav" loop></audio><script>
const audio = document.querySelector('audio');
const report = kind => navigator.sendBeacon('/report?' + new URLSearchParams({
  page: location.pathname, kind, time: audio.currentTime
}));
document.querySelector('input').addEventListener('click', () => audio.play());
document.querySelector('input').addEventListener('keydown', e => { if (e.key === 'z') report('typing'); });
audio.addEventListener('timeupdate', () => report('playhead'));
</script>'''


def verify(app, controls, profile, server, times, typed, pending, release):
    env = {**os.environ, 'SIGHT_CHROMIUM_FIXTURE_PORT': str(server.server_port),
           'SIGHT_CHROMIUM_STORAGE_RUN': profile.name.removeprefix('sight-storage-')}
    env.pop('SIGHT_CHROMIUM_QUALIFY_KEYCHAIN', None)
    base = f'http://127.0.0.1:{server.server_port}'
    with subprocess.Popen([app / 'Contents/MacOS/Sight', '-AppleKeyboardUIMode', '3'], env=env) as browser:
        def command(action, value='', check=True):
            return subprocess.run([controls, str(browser.pid), action, value], timeout=10,
                                  check=check, capture_output=True, text=True)

        def present(identifier):
            return command('exists', identifier, False).returncode == 0

        def state(index, label):
            until(lambda: command('audio-state', f'tab-audio-{index}', False).stdout.strip() == label,
                  f'engine-backed {label} state for row {index}')

        def play(page, index):
            command('address', base + page)
            state(index, 'Unmuted')
            until(lambda: command('edit', 'play', False).returncode == 0, 'gesture in displayed page')
            until(lambda: times.get(page, 0) > 0, page + ' started playing')

        def progressing(*pages):
            start = {page: times[page] for page in pages}
            until(lambda: all(times[page] > start[page] + .25 for page in pages), 'playback continuity')

        try:
            until(lambda: present('address'), 'Sight window')
            command('download-activate')
            command('standard-window')
            play('/regular', 0)
            command('click-control', 'tab-audio-0')
            state(0, 'Muted')
            command('click-control', 'tab-audio-0')
            state(0, 'Unmuted')
            assert pending.is_set(), 'The slow resource must still be pending during mute and unmute'
            release.set()
            command('new-tab')
            play('/foreground', 1)
            command('click-control', 'tab-audio-0')
            state(0, 'Muted')
            state(1, 'Unmuted')
            command('page-key')
            until(lambda: '/foreground' in typed, 'foreground typing after background mute')
            progressing('/foreground', '/regular')

            # Traverse the window's normal key loop starting in the foreground page.
            for _ in range(12):
                command('tab-key')
                if command('find-focused', 'tab-audio-0', False).returncode == 0:
                    break
            else:
                raise AssertionError('Mute action was unreachable with Tab')
            command('keyboard-press', 'tab-audio-0')
            state(0, 'Unmuted')
            assert command('address-is', base + '/foreground', False).returncode == 0
            state(1, 'Unmuted')
            command('private')
            play('/private', 2)
            command('press', 'tab-1')
            command('click-control', 'tab-audio-2')
            state(2, 'Muted')
            state(0, 'Unmuted')
            state(1, 'Unmuted')
            progressing('/private', '/regular', '/foreground')
            command('press', 'tab-2')
            command('close')
            until(lambda: not present('tab-2'), 'private tab closed')
            command('private')
            until(lambda: present('tab-2') and not present('tab-audio-2'), 'fresh private tab without a browser')
            play('/fresh', 2)
            state(2, 'Unmuted')
            command('click-control', 'tab-audio-2')
            state(2, 'Muted')
            renderers = [pid for pid, args in engine_helpers(app, browser.pid) if '--type=renderer' in args.split()]
            assert renderers
            for pid in renderers:
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            until(lambda: present('page-error') and not present('tab-audio-2'), 'retired renderer has no mute action')
            command('press', 'reload')
            state(2, 'Muted')
            command('click-control', 'tab-audio-2')
            state(2, 'Unmuted')
            command('quit')
            assert browser.wait(timeout=12) == 0
        finally:
            if browser.poll() is None:
                command('quit', check=False)
                try:
                    browser.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    browser.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    app = parser.parse_args().app.resolve(strict=True)
    with (app / 'Contents/Info.plist').open('rb') as info:
        assert app.name == 'ChromiumStudy.app' and plistlib.load(info)['CFBundleIdentifier'] == 'org.sightbrowser.ChromiumStudy'
    wav = io.BytesIO()
    with wave.open(wav, 'wb') as out:
        out.setparams((1, 2, 8000, 0, 'NONE', ''))
        out.writeframes(bytes(8000 * 2 * 90))
    times, typed = {}, set()
    pending, release = Event(), Event()

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == '/hold':
                pending.set()
                release.wait(timeout=30)
                pending.clear()
                self.send_response(204)
                self.end_headers()
                return
            sound = self.path == '/silence.wav'
            body = wav.getvalue() if sound else PAGE
            if self.path == '/regular':
                body += b'<img src="/hold" alt="">'
            self.send_response(200)
            self.send_header('Content-Type', 'audio/wav' if sound else 'text/html')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            parts = urlsplit(self.path)
            if parts.path != '/report':
                self.send_error(404)
                return
            params = parse_qs(parts.query)
            page = params['page'][0]
            if params['kind'][0] == 'typing':
                typed.add(page)
            else:
                times[page] = float(params['time'][0])
            self.send_response(204)
            self.end_headers()

        def log_message(self, *args):
            pass

    temp = Path(subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip()).resolve()
    profile = temp / ('sight-storage-' + str(uuid.uuid4()).upper())
    with tempfile.TemporaryDirectory() as work, ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        controls = Path(work) / 'controls'
        subprocess.run(['xcrun', 'swiftc', Path(__file__).with_name('controls.swift'), '-o', controls], check=True)
        profile.mkdir(mode=0o700)
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            verify(app, controls, profile, server, times, typed, pending, release)
        finally:
            release.set()
            server.shutdown()
            shutil.rmtree(profile)
    print('PASS output mute during loading, pointer and keyboard output mute, foreground focus, independent playing tabs, fresh private tab and renderer recovery')


if __name__ == '__main__':
    main()
