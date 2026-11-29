# SPDX-License-Identifier: MPL-2.0
"""Drive Sight's Find bar and observe the actual embedded Chromium viewport on macOS."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import tempfile
from threading import Thread
import time
from urllib.parse import urlsplit
import uuid

from check import engine_helpers, until
from download_retention import contains_marker


class Fixture:
    def __init__(self):
        self.counts = {'first': 3, 'second': 2, 'private': 1}
        self.events = []

    def handler(self):
        fixture = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                page = urlsplit(self.path).path.lstrip('/')
                if page not in fixture.counts:
                    self.send_error(404)
                    return
                self.send_response(200)
                self.send_header('Cache-Control', 'no-store')
                self.send_header('Content-Type', 'text/html; charset=utf-8')
                self.end_headers()
                words = ('Copper', 'COPPER', 'coPPeR')[:fixture.counts[page]]
                sections = ''.join(f'<section><h2>{word}</h2></section>' for word in words)
                self.wfile.write(f'''<!doctype html><title>Find fixture {page}</title>
<style>body{{margin:32px;font:18px system-ui}}section{{min-height:180vh}}</style>
<h1>Field notes</h1>{sections}<script>
function report(event) {{
  const visible = [...document.querySelectorAll('h2')].findIndex(e => {{
    const r = e.getBoundingClientRect(); return r.bottom >= 0 && r.top < innerHeight
  }});
  navigator.sendBeacon('/viewport', JSON.stringify({{page:'{page}', event, y:scrollY, match:visible+1}}));
}}
addEventListener('scroll', () => report('scroll'));
addEventListener('load', () => report('load'));
addEventListener('keydown', e => {{ if (e.key === 'z') report('page-key'); }});
</script>'''.encode())

            def do_POST(self):
                if self.path != '/viewport':
                    self.send_error(404)
                    return
                fixture.events.append(json.loads(self.rfile.read(int(self.headers['Content-Length']))))
                self.send_response(204)
                self.end_headers()

            def log_message(self, *args):
                pass

        return Handler


def verify(app, controls, profile, fixture, server):
    env = {**os.environ, 'SIGHT_CHROMIUM_FIXTURE_PORT': str(server.server_port),
           'SIGHT_CHROMIUM_STORAGE_RUN': profile.name.removeprefix('sight-storage-')}
    env.pop('SIGHT_CHROMIUM_QUALIFY_KEYCHAIN', None)
    base = f'http://127.0.0.1:{server.server_port}'
    needle = 'private-find-' + uuid.uuid4().hex

    with subprocess.Popen([app / 'Contents/MacOS/Sight', '-AppleKeyboardUIMode', '3'], env=env) as process:
        def command(action, value='', required=True):
            result = subprocess.run([controls, str(process.pid), action, value], capture_output=True, text=True, timeout=8)
            if required and result.returncode:
                raise AssertionError('Native control failed: ' + action)
            return result

        def succeeds(action, value=''):
            return command(action, value, required=False).returncode == 0

        def present(identifier):
            return succeeds('exists', identifier)

        def select_page(name, reload=False):
            start = len(fixture.events)
            if reload:
                command('press', 'reload')
            else:
                command('address', base + '/' + name)
            until(lambda: any(x['page'] == name and x['event'] == 'load' for x in fixture.events[start:]),
                  'new Chromium document ' + name)

        def open_find():
            command('find-open')
            until(lambda: succeeds('find-focused', 'find-in-page'), 'focused native Find field')

        def clear_result():
            until(lambda: not present('find-result'), 'prior Find feedback removed')

        def result(text):
            until(lambda: succeeds('find-result', text), 'native Find result ' + text)

        def search(query, expected):
            command('find-type', query)
            result(expected)

        def visible_match(index):
            deadline = time.monotonic() + 3
            while True:
                latest = next(e for e in reversed(fixture.events) if e['page'] == 'first')
                if latest['match'] == index or time.monotonic() >= deadline:
                    return latest['match'], latest['y']
                time.sleep(.05)

        try:
            until(lambda: present('address'), 'Sight window')
            command('download-activate')
            command('standard-window')
            select_page('first')
            until(lambda: command('menu-state', 'Find in Page').stdout.strip() == 'enabled', 'enabled Find in Page')

            open_find()
            search('cOpPeR', '1 of 3')
            first = visible_match(1)
            command('find-submit')
            result('2 of 3')
            second = visible_match(2)
            command('find-next')
            result('3 of 3')
            third = visible_match(3)
            command('find-submit')
            result('1 of 3')
            wrap = visible_match(1)
            command('find-previous')
            result('3 of 3')
            back = visible_match(3)
            observed, offsets = zip(first, second, third, wrap, back)
            print(f'Native ordinals (1, 2, 3, 1, 3), visible matches {observed}, scrollY {offsets}', flush=True)

            command('find-submit-backwards')
            result('2 of 3')
            command('find-submit')
            result('3 of 3')
            command('find-submit')
            result('1 of 3')
            command('find-submit-backwards')
            result('3 of 3')
            for dismiss in [('find-escape',), ('press', 'close-find')]:
                start = len(fixture.events)
                command(*dismiss)
                until(lambda: not present('find-in-page'), 'Find dismissed')
                command('page-key')
                until(lambda: any(x['page'] == 'first' and x['event'] == 'page-key'
                                  for x in fixture.events[start:]), 'typing returned to the page')
                open_find()
                search('cOpPeR', '1 of 3')
            print('PASS Shift+Return and page focus after Escape and Close', flush=True)

            command('press', 'find-match-case')
            result('No matches')
            open_find()
            search('COPPER', '1 of 1')
            command('find-next')
            result('1 of 1')
            command('find-previous')
            result('1 of 1')
            command('find-toggle-case')
            result('1 of 3')
            command('find-toggle-case')
            result('1 of 1')
            command('find-escape')
            until(lambda: not present('find-in-page'), 'Escape closed exact search')
            open_find()
            search('cOpPeR', '1 of 3')
            print('PASS exact capitalization, mode changes and case-insensitive reopen', flush=True)

            open_find()
            command('find-type-and-next', 'COPPER')
            result('2 of 3')
            search('not in these notes', 'No matches')
            time.sleep(.25)
            assert succeeds('find-result', 'No matches'), 'Superseded query changed the current Find result'
            command('find-type', '')
            clear_result()
            command('find-submit')
            assert succeeds('find-empty') and not present('find-result')
            command('find-escape')
            until(lambda: not present('find-in-page'), 'Escape closed Find')
            open_find()
            assert succeeds('find-empty')
            search('copper', '1 of 3')

            fixture.counts['first'] = 1
            select_page('first', reload=True)
            clear_result()
            open_find()
            search('copper', '1 of 1')
            print('PASS search while typing, immediate Next, no matches, clearing, Escape and same-address reload', flush=True)

            command('new-tab')
            until(lambda: present('tab-1'), 'second tab')
            select_page('second')
            clear_result()
            command('find-split', 'Find fixture first')
            until(lambda: present('split-divider'), 'native split divider')
            command('find-left-pane')
            open_find()
            search('copper', '1 of 2')
            command('find-submit')
            command('find-right-pane')
            clear_result()
            open_find()
            search('copper', '1 of 1')
            command('close')
            until(lambda: not present('split-divider'), 'selected split pane closed')
            clear_result()
            open_find()
            search('copper', '1 of 2')
            print('PASS focused split pane, tab closure and stale result invalidation', flush=True)

            renderers = [pid for pid, args in engine_helpers(app, process.pid) if '--type=renderer' in args.split()]
            assert renderers
            for pid in renderers:
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            until(lambda: present('page-error'), 'native renderer failure')
            clear_result()
            select_page('second', reload=True)
            open_find()
            search('copper', '1 of 2')
            command('find-escape')

            command('private')
            until(lambda: present('tab-1'), 'private tab')
            select_page('private')
            before = command('find-pasteboard-generation').stdout.strip()
            open_find()
            search(needle, 'No matches')
            command('find-escape')
            command('close')
            until(lambda: not present('tab-1'), 'last private tab closed')
            after = command('find-pasteboard-generation').stdout.strip()
            assert before == after, 'macOS Find pasteboard changed during private Find'
            open_find()
            assert succeeds('find-empty')
            command('quit')
            assert process.wait(timeout=15) == 0
            assert any(profile.glob('Workspace-*/session.json')), 'Missing retained workspace'
            needles = [needle.encode(encoding) for encoding in ('utf-8', 'utf-16-le', 'utf-16-be')]
            assert not any(contains_marker(path, needles) for path in profile.rglob('*')), 'Private Find term persisted'
            print('PASS renderer recovery, unchanged macOS Find pasteboard generation and no private term in retained files', flush=True)
            assert observed == (1, 2, 3, 1, 3), 'Chromium did not reveal the active Find match'
            assert offsets[0] < offsets[1] < offsets[2] and offsets[3] < offsets[1] < offsets[4]
            print('PASS case-insensitive forward, wrap and keyboard Previous reveal the active match', flush=True)
        finally:
            if process.poll() is None:
                try:
                    command('quit', required=False)
                    process.wait(timeout=6)
                except subprocess.TimeoutExpired:
                    process.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    app = parser.parse_args().app.resolve(strict=True)
    with (app / 'Contents/Info.plist').open('rb') as f:
        assert app.name == 'ChromiumStudy.app' and plistlib.load(f)['CFBundleIdentifier'] == 'org.sightbrowser.ChromiumStudy'
    temp = Path(subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip()).resolve()
    profile = temp / ('sight-storage-' + str(uuid.uuid4()).upper())
    fixture = Fixture()
    with tempfile.TemporaryDirectory() as work, ThreadingHTTPServer(('127.0.0.1', 0), fixture.handler()) as server:
        controls = Path(work) / 'controls'
        subprocess.run(['xcrun', 'swiftc', Path(__file__).with_name('controls.swift'), '-o', controls], check=True)
        profile.mkdir(mode=0o700)
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            verify(app, controls, profile, fixture, server)
        finally:
            server.shutdown()
            shutil.rmtree(profile)


if __name__ == '__main__':
    main()
