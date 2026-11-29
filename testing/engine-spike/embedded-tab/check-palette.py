# SPDX-License-Identifier: MPL-2.0
"""Verify ephemeral page-body matches in Sight's native Chromium command palette."""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import subprocess
import tempfile
from threading import Thread

from check import engine_helpers, until


class Fixture(BaseHTTPRequestHandler):
    revision = 0
    dormant_requests = 0
    race_requests = 0

    def do_GET(self):
        status, mime = 200, 'text/html'
        if self.path == '/article':
            Fixture.revision += 1
            marker = 'juniperquartz' if Fixture.revision == 1 else 'orchardmarble'
            body = f'''<title>Field notebook</title><p>{marker}</p>
                <form>formcopper</form><textarea>editcopper</textarea><p style="display:none">hiddencopper</p>
                <div contenteditable>canvascopper</div><iframe src="/child"></iframe>
                <input aria-label="Field entry" oninput="document.querySelector('p').textContent='cedarfragment';history.pushState(null,'','#chapter')">
                <script>window.getComputedStyle = () => {{ throw Error("main world"); }};</script>
                <p>{"x" * 8200}beyondindexcap</p>'''
        elif self.path == '/race':
            Fixture.race_requests += 1
            marker = 'supersededcopper' if Fixture.race_requests == 1 else 'currentcopper'
            body = f'<title>Revision notebook</title><p>{marker}</p>'
        elif self.path == '/dormant':
            Fixture.dormant_requests += 1
            body = '<title>Parked notebook</title><p>cobaltarbor</p>'
        elif self.path == '/child':
            body = '<p>framecopper</p>'
        elif self.path == '/private':
            body = '<title>Temporary notebook</title><p>midnightcedar</p>'
        elif self.path == '/plain':
            mime, body = 'text/plain', 'plaincopper'
        elif self.path == '/error':
            status, body = 404, '<title>Missing</title><p>errorcopper</p>'
        else:
            body = '<title>Other tab</title><a href="/dormant">Park notebook</a>'
        data = body.encode()
        self.send_response(status)
        self.send_header('Content-Type', mime)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


def verify(app, work, port):
    controls = work / 'controls'
    subprocess.run(['xcrun', 'swiftc', Path(__file__).with_name('controls.swift'), '-o', controls], check=True)
    env = {**os.environ, 'SIGHT_CHROMIUM_FIXTURE_PORT': str(port)}
    env.pop('SIGHT_CHROMIUM_QUALIFY_KEYCHAIN', None)
    with subprocess.Popen([app / 'Contents/MacOS/Sight'], env=env) as process:
        def command(action, value='', check=True):
            return subprocess.run([controls, str(process.pid), action, value], check=check,
                                  text=True, capture_output=True, timeout=8)

        def exists(identifier):
            return command('exists', identifier, False).returncode == 0

        def visit(path):
            url = f'http://127.0.0.1:{port}/{path}'
            command('address', url)
            until(lambda: command('address-is', url, False).returncode == 0, path)
            until(lambda: command('menu-state', 'Reload Page From Origin').stdout.strip() == 'enabled',
                  'settled ' + path)

        def search(word, tab=None, activate=False):
            command('palette-open')
            until(lambda: exists('palette-query'), 'palette')
            command('palette-query', word)

            def expected():
                rows = command('palette-rows').stdout.splitlines()
                # The query's own fallback row proves asynchronous results belong to this input.
                if not any(word in row and 'Search the web' in row for row in rows):
                    return False
                matches = [row for row in rows if 'Tab · ' in row]
                return (len(matches) == 1 and tab in matches[0]) if tab else not matches

            until(expected, 'palette result for ' + word)
            command('find-submit' if activate else 'find-escape')
            until(lambda: not exists('palette-query'), 'palette closed')

        try:
            until(lambda: exists('address'), 'Sight window')
            command('download-activate')
            command('standard-window')
            visit('article')
            search('juniperquartz', 'Field notebook')
            command('new-tab')
            until(lambda: exists('tab-1'), 'new regular tab')
            visit('other')
            search('juniperquartz', 'Field notebook', activate=True)
            until(lambda: command('address-is', f'http://127.0.0.1:{port}/article', False).returncode == 0,
                  'Return selected the background body match')
            for term in ('formcopper', 'editcopper', 'hiddencopper', 'canvascopper', 'framecopper', 'beyondindexcap'):
                search(term)
            command('press', 'reload')
            search('orchardmarble', 'Field notebook')
            search('juniperquartz')
            command('edit', 'z')
            until(lambda: command('address-is', f'http://127.0.0.1:{port}/article#chapter', False).returncode == 0,
                  'same-document transition')
            search('cedarfragment', 'Field notebook')
            search('orchardmarble')
            assert Fixture.revision == 2
            visit('error')
            search('cedarfragment')
            search('errorcopper')
            visit('race')
            command('press', 'reload')
            search('currentcopper', 'Revision notebook')
            search('supersededcopper')
            visit('plain')
            search('plaincopper')
            command('private')
            until(lambda: exists('tab-2'), 'new private tab')
            visit('private')
            search('temporary', 'Temporary notebook')
            search('midnightcedar')
            command('close')
            until(lambda: not exists('tab-2'), 'private tab closed')
            search('midnightcedar')
            command('press', 'tab-1')
            until(lambda: command('address-is', f'http://127.0.0.1:{port}/other', False).returncode == 0,
                  'returned to link source')
            command('background-link', 'Park notebook')
            until(lambda: exists('tab-2'), 'background tab')
            search('cobaltarbor')
            assert Fixture.dormant_requests == 0
            command('press', 'tab-2')
            search('cobaltarbor', 'Parked notebook')
            assert Fixture.dormant_requests == 1
            root_arg = next(arg for _, args in engine_helpers(app, process.pid) for arg in args.split()
                            if arg.startswith('--user-data-dir='))
            root = Path(root_arg.partition('=')[2])
            session = until(lambda: next(root.glob('*/session.json'), None), 'local session positive control')
            assert b'/plain' in session.read_bytes()
            files = list(session.parent.glob('*.json'))
            for file in files:
                data = file.read_bytes()
                assert all(marker not in data for marker in (b'juniperquartz', b'orchardmarble', b'cedarfragment', b'midnightcedar', b'cobaltarbor'))
            command('quit')
            assert process.wait(timeout=15) == 0 and not root.exists()
            print('PASS visible background prose, isolated world, exclusions, reload, private mode, dormant tab, and local snapshots')
        finally:
            if process.poll() is None:
                process.terminate()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as scratch, ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            verify(args.app.resolve(strict=True), Path(scratch), server.server_port)
        finally:
            server.shutdown()
