# SPDX-License-Identifier: MPL-2.0
"""Exercise the Chromium cookie, IndexedDB and service worker inventories and frozen removal review in an owned mock-keychain profile."""
import argparse
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import sqlite3
import subprocess
import tempfile
from threading import Event, Thread
import uuid

from check import until


class Fixture(BaseHTTPRequestHandler):
    observations = {}
    replacements = {}

    def do_GET(self):
        if re.fullmatch(r'/release/[a-f0-9]{32}', self.path):
            gate = self.replacements.get(self.path.split('/')[-1])
            if not gate:
                self.send_error(404)
                return
            started, release = gate
            started.set()
            self.send_response(204 if release.wait(timeout=30) else 408)
            self.end_headers()
            return
        if self.path == '/worker.js':
            self.send_response(200)
            self.send_header('Content-Type', 'application/javascript')
            self.end_headers()
            self.wfile.write(b'self.addEventListener("install", () => self.skipWaiting());')
            return
        if self.path.startswith('/database?'):
            self.send_response(200)
            self.send_header('Content-Type', 'text/html')
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.wfile.write(Path(__file__).with_name('database-fixture.html').read_bytes())
            return
        page = re.fullmatch(r'/(regular|private|named|read)-[a-f0-9]{32}', self.path)
        if not page:
            self.send_error(404)
            return
        token = self.path[1:]
        seed = page[1]
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Cache-Control', 'no-store')
        if seed in ('regular', 'private', 'named'):
            self.send_header('Set-Cookie', f'sample={seed}; Path=/; HttpOnly; Max-Age=86400')
        self.end_headers()
        script = "localStorage.setItem('fixture', 'kept');" if seed in ('regular', 'private', 'named') else ''
        self.wfile.write(f"""<title>Cookie fixture</title><script>{script}
          fetch('/result/{token}', {{method:'POST', body:JSON.stringify(
            [localStorage.getItem('fixture'), document.cookie])}});
          </script>""".encode())

    def do_POST(self):
        if re.fullmatch(r'/database-result/[a-f0-9]{32}', self.path):
            size = int(self.headers.get('Content-Length', '0'))
            if not 0 < size <= 1024:
                self.send_error(400)
                return
            self.observations[self.path.split('/')[-1]] = json.loads(self.rfile.read(size))
            self.send_response(204)
            self.end_headers()
            return
        if not re.fullmatch(r'/result/(regular|private|named|read)-[a-f0-9]{32}', self.path):
            self.send_error(404)
            return
        token = self.path.removeprefix('/result/')
        size = int(self.headers.get('Content-Length', '0'))
        if not 0 < size <= 1024:
            self.send_error(400)
            return
        self.observations[token] = (self.headers.get('Cookie', ''), json.loads(self.rfile.read(size)))
        self.send_response(204)
        self.end_headers()

    def log_message(self, *args):
        pass


@contextmanager
def launched(app, controls, env):
    with subprocess.Popen([app / 'Contents/MacOS/Sight'], env=env) as process:
        def command(action, value='', required=True):
            return subprocess.run([controls, str(process.pid), action, value], capture_output=True,
                                  text=True, check=required, timeout=8)
        try:
            until(lambda: command('exists', 'address', False).returncode == 0, 'address field')
            command('download-activate')
            command('standard-window')
            yield command
            command('quit')
            assert process.wait(timeout=15) == 0
        finally:
            if process.poll() is None:
                process.kill()


def seed_sibling_domains(root):
    # There is only one network host in the study. Seed two extra domain keys in the
    # closed, disposable database, then require Chromium to exhibit both in the live UI.
    databases = list((root / 'Sight Default').rglob('Cookies'))
    assert len(databases) == 1 and not databases[0].is_symlink()
    with sqlite3.connect(databases[0]) as db:
        db.row_factory = sqlite3.Row
        original = db.execute("select * from cookies where host_key='127.0.0.1' and name='sample'").fetchone()
        assert original is not None and original['is_httponly'] == 1
        for index, domain in enumerate(('sibling.example.test', '.example.test'), 1):
            row = dict(original)
            row.update(host_key=domain, name='fixture', value='synthetic', encrypted_value=b'',
                       creation_utc=row['creation_utc'] + index)
            columns = ','.join(row)
            placeholders = ','.join('?' for _ in row)
            db.execute(f'insert into cookies ({columns}) values ({placeholders})', list(row.values()))


def verify(app, work, root, port):
    controls = work / 'controls'
    subprocess.run(['xcrun', 'swiftc', Path(__file__).with_name('controls.swift'), '-o', controls], check=True)
    env = {**os.environ, 'SIGHT_CHROMIUM_FIXTURE_PORT': str(port),
           'SIGHT_CHROMIUM_PARTITION_FIXTURE': '1',
           'SIGHT_CHROMIUM_STORAGE_RUN': root.name.removeprefix('sight-storage-')}
    env.pop('SIGHT_CHROMIUM_QUALIFY_KEYCHAIN', None)

    def visit(command, seed, expected):
        token = seed + '-' + uuid.uuid4().hex
        command('address', f'http://127.0.0.1:{port}/{token}')
        cookie, values = until(lambda: Fixture.observations.get(token), 'fixture observation')
        assert cookie == expected and values == ['kept', ''], 'Unexpected cookie or local storage state'

    origin = f'http://127.0.0.1:{port}'
    chosen = origin + ' · Embedded under http://a.localhost'

    def database(command, host, marker, *, seed=False, cleared=False, mail_removed=False):
        token = uuid.uuid4().hex
        action = 'seed' if seed else 'read'
        command('address', f'http://{host}:{port}/database?token={token}&marker={marker}&action={action}')
        state = until(lambda: Fixture.observations.get(token), f'{action} database under {host}')
        scopes = ['/docs/'] if mail_removed else ['/docs/', '/mail/', '/mail/drafts/']
        assert state == [marker, None if cleared else marker, scopes, marker], f'Unexpected stored data under {host}'

    def visible(command, label):
        until(lambda: command('ui-text', label, False).returncode == 0, label)

    def switch_profile(command, name, create=False):
        command('press', 'profile-switcher')
        item = 'New Profile…' if create else name
        until(lambda: command('profile-item', item, False).returncode == 0, 'profile menu item')
        if create:
            until(lambda: command('profile-name', name, False).returncode == 0, 'create profile')
        visible(command, 'Profiles: ' + name)

    menu = 'Manage Website Data…'
    with launched(app, controls, env) as command:
        command('menu-select', menu)
        visible(command, 'No website data reported.')
        visible(command, '0 registrations reported')
        command('ui-button', 'Done')
        for host in ('127.0.0.1', 'a.localhost', 'b.localhost'):
            database(command, host, host, seed=True)
        visit(command, 'regular', 'sample=regular')
        visit(command, 'read', 'sample=regular')
    seed_sibling_domains(root)
    with launched(app, controls, env) as command:
        visit(command, 'read', 'sample=regular')
        switch_profile(command, 'Cookie Fixture', create=True)
        command('menu-select', menu)
        visible(command, 'No website data reported.')
        visible(command, '0 registrations reported')
        command('ui-button', 'Done')
        database(command, 'a.localhost', 'named', seed=True)
        visit(command, 'named', 'sample=named')
        visit(command, 'read', 'sample=named')
        switch_profile(command, 'Default')
        visit(command, 'read', 'sample=regular')
        command('private')
        until(lambda: command('exists', 'tab-1', False).returncode == 0, 'private tab')
        database(command, 'a.localhost', 'private', seed=True)
        visit(command, 'private', 'sample=private')
        assert command('menu-state', menu).stdout.strip() == 'disabled'
        command('press', 'tab-0')
        until(lambda: command('menu-state', menu).stdout.strip() == 'enabled', 'regular tab')
        command('menu-select', menu)
        visible(command, '3 cookies across 3 domains')
        for scope in ('First-party storage', 'Embedded under http://a.localhost', 'Embedded under http://b.localhost'):
            visible(command, 'IndexedDB storage for ' + origin + ' · ' + scope)
        visible(command, '9 registrations reported')
        worker = origin + '/mail/ · Embedded under http://a.localhost'
        drafts = origin + '/mail/drafts/ · Embedded under http://a.localhost'
        command('cleanup-filter', '/mail/')
        visible(command, 'Service workers for ' + worker)
        command('worker-toggle', worker)
        command('worker-toggle', drafts)
        command('ui-button', 'Review Selection…')
        visible(command, worker + ', Service workers')
        visible(command, drafts + ', Service workers')
        command('ui-button', 'Cancel')
        command('ui-button', 'Done')
        database(command, 'a.localhost', 'a.localhost')
        command('menu-select', menu)
        visible(command, '3 cookies across 3 domains')
        command('cleanup-filter', '/mail/')
        visible(command, 'Service workers for ' + worker)
        command('worker-toggle', worker)
        command('worker-toggle', drafts)
        command('ui-button', 'Review Selection…')
        command('ui-button', 'Clear Selected Data')
        visible(command, 'Chromium confirmed the selected service workers were unregistered.')
        command('ui-button', 'Done')
        database(command, 'a.localhost', 'a.localhost', mail_removed=True)
        database(command, 'b.localhost', 'b.localhost')
        database(command, '127.0.0.1', '127.0.0.1')
        command('menu-select', menu)
        visible(command, '3 cookies across 3 domains')
        command('database-measured', chosen)
        command('database-toggle', chosen)
        command('ui-button', 'Review Selection…')
        visible(command, chosen + ', IndexedDB storage')
        command('ui-button', 'Cancel')
        command('ui-button', 'Done')
        database(command, 'a.localhost', 'a.localhost', mail_removed=True)
        command('menu-select', menu)
        visible(command, 'IndexedDB storage for ' + chosen)
        command('database-toggle', chosen)
        command('ui-button', 'Review Selection…')
        command('ui-button', 'Clear Selected Data')
        visible(command, 'The selected data no longer appears in this profile.')
        command('ui-button', 'Done')
        database(command, 'a.localhost', 'a.localhost', cleared=True, mail_removed=True)
        database(command, 'b.localhost', 'b.localhost')
        database(command, '127.0.0.1', '127.0.0.1')
        visit(command, 'read', 'sample=regular')
        command('menu-select', menu)
        visible(command, '3 cookies across 3 domains')
        command('cookie-toggle', '127.0.0.1')
        command('ui-button', 'Review Selection…')
        visible(command, 'You may be signed out and lose site preferences.')
        command('ui-button', 'Cancel')
        command('ui-button', 'Done')
        visit(command, 'read', 'sample=regular')
        command('menu-select', menu)
        visible(command, '3 cookies across 3 domains')
        command('cookie-toggle', '127.0.0.1')
        command('cookie-toggle', '.example.test')
        command('ui-button', 'Review Selection…')
        command('ui-button', 'Clear Selected Data')
        visible(command, 'The selected data no longer appears in this profile.')
        visible(command, 'Cookies for sibling.example.test')
        command('ui-button', 'Done')
        visit(command, 'read', '')
        command('press', 'tab-1')
        database(command, 'a.localhost', 'private')
        visit(command, 'read', 'sample=private')
        command('close')
        until(lambda: command('exists', 'tab-1', False).returncode != 0, 'private tab closed')
        switch_profile(command, 'Cookie Fixture')
        command('menu-select', menu)
        visible(command, '3 registrations reported')
        visible(command, 'IndexedDB storage for ' + chosen)
        for scope in ('First-party storage', 'Embedded under http://b.localhost'):
            assert command('ui-text', 'IndexedDB storage for ' + origin + ' · ' + scope, False).returncode != 0
        command('ui-button', 'Done')
        database(command, 'a.localhost', 'named')
        visit(command, 'read', 'sample=named')
        switch_profile(command, 'Default')
    with launched(app, controls, env) as command:
        database(command, 'a.localhost', 'a.localhost', cleared=True, mail_removed=True)
        database(command, 'b.localhost', 'b.localhost')
        database(command, '127.0.0.1', '127.0.0.1')
        visit(command, 'read', '')
        command('menu-select', menu)
        visible(command, 'Cookies for sibling.example.test')
        visible(command, '7 registrations reported')
        assert command('ui-text', 'Cookies for .example.test', False).returncode != 0
        assert command('ui-text', 'Cookies for 127.0.0.1', False).returncode != 0
        command('ui-button', 'Done')
        # Replace a registration while its confirmation is open. The new installation
        # has the same scope and partition but a different engine registration ID.
        token = uuid.uuid4().hex
        started, release = Event(), Event()
        Fixture.replacements[token] = started, release
        command('address', origin + '/database?action=replace-after-review&marker=127.0.0.1&token=' + token)
        assert started.wait(timeout=8)
        command('menu-select', menu)
        visible(command, '7 registrations reported')
        command('cleanup-filter', '/mail/')
        first_party_worker = origin + '/mail/ · First-party storage'
        visible(command, 'Service workers for ' + first_party_worker)
        command('worker-toggle', first_party_worker)
        command('ui-button', 'Review Selection…')
        visible(command, first_party_worker + ', Service workers')
        release.set()
        until(lambda: Fixture.observations.get(token), 'replacement registered')
        command('ui-button', 'Clear Selected Data')
        visible(command, 'Chromium couldn’t confirm removal. Review the refreshed list.')
        command('ui-button', 'Done')
        database(command, '127.0.0.1', '127.0.0.1')
    print('PASS empty inventory, review and cancel, exact partition and domain removal, scoped worker unregistration, replacement during review, surviving cached and IndexedDB values, HttpOnly cookie removal, local storage, named profile and private isolation, and restart')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    app = parser.parse_args().app.resolve(strict=True)
    with (app / 'Contents/Info.plist').open('rb') as info:
        if plistlib.load(info).get('CFBundleIdentifier') != 'org.sightbrowser.ChromiumStudy':
            parser.error('expected the embedded Chromium study bundle')
    tmp = Path(subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip()).resolve()
    root = tmp / ('sight-storage-' + str(uuid.uuid4()).upper())
    with tempfile.TemporaryDirectory() as scratch, ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        root.mkdir(mode=0o700)
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            verify(app, Path(scratch), root, server.server_port)
        finally:
            server.shutdown()
            shutil.rmtree(root)
