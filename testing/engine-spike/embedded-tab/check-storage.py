# SPDX-License-Identifier: MPL-2.0
"""Verify Sight's synthetic Chromium cookie and private-storage lifecycle on macOS."""

import argparse
from contextlib import contextmanager
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import math
import mmap
import os
from pathlib import Path
import plistlib
import shutil
import sqlite3
import subprocess
import tempfile
from threading import Thread
import uuid

from check import until


def token():
    return uuid.uuid4().hex


def require(condition, message):
    if not condition:
        raise AssertionError(message)


class Fixture:
    def __init__(self):
        self.regular_cookie = ('regular_' + token(), token())
        self.private_cookie = ('private_' + token(), token())
        self.regular_storage = token()
        self.private_storage = token()
        self.private_paths = []
        self.pages = {}
        self.events = {}

    def page(self, private, write):
        key = token()
        if private:
            self.private_paths.append(key)
        cookie = self.private_cookie if private else self.regular_cookie
        storage = self.private_storage if private else self.regular_storage
        self.pages[key] = (cookie if write else None, storage if write else None)
        return key

    def handler(self):
        fixture = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                key = self.path.removeprefix('/page/')
                if key not in fixture.pages:
                    self.send_error(404)
                    return
                cookie, storage = fixture.pages[key]
                self.send_response(200)
                self.send_header('Cache-Control', 'no-store')
                self.send_header('Content-Type', 'text/html; charset=utf-8')
                if cookie:
                    self.send_header('Set-Cookie', f'{cookie[0]}={cookie[1]}; Path=/; HttpOnly; Max-Age=86400; SameSite=Strict')
                self.end_headers()
                write = f'localStorage.setItem("sample", {json.dumps(storage)});' if storage else ''
                self.wfile.write(f'''<!doctype html><title>Storage check</title><p>Storage check</p><script>
{write}
fetch("/observed/{key}", {{method:"POST", body:JSON.stringify({{
    stored:localStorage.getItem("sample"), scriptCookie:document.cookie, ratio:devicePixelRatio
}})}});
</script>'''.encode())

            def do_POST(self):
                key = self.path.removeprefix('/observed/')
                if key not in fixture.pages:
                    self.send_error(404)
                    return
                cookie = SimpleCookie(self.headers.get('Cookie', ''))
                data = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                fixture.events[key] = (dict((k, m.value) for k, m in cookie.items()), data,
                                       'Chrome/' in self.headers.get('User-Agent', ''))
                self.send_response(204)
                self.end_headers()

            def log_message(self, *args):
                pass

        return Handler


def bundle_metadata(app, real):
    expected = ('StorageQualification.app', 'com.sightbrowser.Sight') if real else (
        'ChromiumStudy.app', 'org.sightbrowser.ChromiumStudy')
    with (app / 'Contents/Info.plist').open('rb') as file:
        info = plistlib.load(file)
    require((app.name, info['CFBundleIdentifier']) == expected, 'Unexpected bundle name or identifier')
    subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True, capture_output=True)
    signature = subprocess.run(['codesign', '-d', '-r-', '--verbose=4', app], check=True,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True).stdout
    lines = dict(line.split('=', 1) for line in signature.splitlines() if '=' in line)
    identity = (lines.get('TeamIdentifier'), next((line for line in signature.splitlines()
                                                  if line.startswith('designated => ')), None))
    if real:
        require(identity[0] and identity[0] != 'not set' and identity[1]
                and 'Authority=Developer ID Application:' in signature, 'A signed Developer ID application is required')
    return info['CFBundleVersion'], lines['CDHash'], identity


@contextmanager
def launched(app, controls, env, real):
    control_env = {**env, 'SIGHT_CHROMIUM_QUALIFICATION_APP': str(app)} if real else env
    with subprocess.Popen([app / 'Contents/MacOS/Sight'], env=env) as process:
        def control(action, value='', required=True):
            return subprocess.run([controls, str(process.pid), action, value], env=control_env,
                                  check=required, capture_output=True).returncode == 0

        try:
            until(lambda: control('exists', 'address', required=False), 'Sight address field')
            yield control
            control('quit')
            require(process.wait(timeout=15) == 0, 'Normal Quit failed')
        finally:
            if process.poll() is None:
                process.kill()


def visit(control, server, fixture, private=False, write=False, empty=False):
    key = fixture.page(private, write)
    url = f'http://127.0.0.1:{server.server_port}/page/{key}'
    control('address', url)
    cookies, data, chromium = until(lambda: fixture.events.get(key), 'Chromium storage observation')
    cookie = fixture.private_cookie if private else fixture.regular_cookie
    stored = fixture.private_storage if private else fixture.regular_storage
    require(chromium, 'Expected Chromium to load the storage fixture')
    require(data['scriptCookie'] == '', 'HttpOnly cookie became visible to the page')
    require(data['stored'] == (None if empty else stored), 'Unexpected localStorage after navigation')
    require(cookies == ({} if empty else dict([cookie])), 'Missing, altered, or cross-context persistent cookie')
    return data['ratio']


def private_tab(control):
    control('private')
    until(lambda: control('exists', 'tab-1', required=False), 'new private tab')


def close_private(control):
    control('close')
    until(lambda: not control('exists', 'tab-1', required=False)
          and control('exists', 'chromium-page-alloy', required=False), 'last private tab closed and regular page mounted')


def cookie_rows(db, fixture):
    regular = 0
    for name, plain, encrypted, persistent, http_only in db.execute(
            'select name, value, encrypted_value, is_persistent, is_httponly from cookies'):
        require(name != fixture.private_cookie[0], 'Private cookie row persisted')
        if name == fixture.regular_cookie[0]:
            require(plain == '' and encrypted and fixture.regular_cookie[1].encode() not in encrypted
                    and persistent and http_only, 'Regular cookie was not stored as an encrypted, persistent HttpOnly row')
            regular += 1
    return regular


def disk_check(root, fixture):
    snapshots = list(root.glob('Workspace-*/**/session.json'))
    require(len(snapshots) == 1, 'Expected a regular workspace snapshot in the owned run directory')
    databases = list(root.rglob('Cookies'))
    require(databases, 'Missing Chromium cookie database after Quit')
    regular = 0
    regular_db = None
    for path in databases:
        require(not path.is_symlink() and path.is_file(), 'Unexpected cookie database path')
        with sqlite3.connect(path.as_uri() + '?mode=ro', uri=True) as db:
            count = cookie_rows(db, fixture)
            regular += count
            if count:
                regular_db = path
    require(regular == 1, 'Expected one regular encrypted cookie row')
    require(regular_db.is_relative_to(root / 'Sight Default'),
            'The regular workspace wrote cookies outside its dedicated profile')
    # Chromium may encode strings as either 8-bit or UTF-16. Also scan all workspace snapshots and journals.
    markers = [*fixture.private_cookie, fixture.private_storage, *fixture.private_paths, fixture.regular_cookie[1]]
    needles = [marker.encode(encoding) for marker in markers for encoding in ('ascii', 'utf-16-le')]
    for path in root.rglob('*'):
        if not path.is_symlink() and path.is_file() and path.stat().st_size:
            with path.open('rb') as file, mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as contents:
                require(not any(contents.find(n) >= 0 for n in needles),
                        'Found a private marker or plaintext cookie in the persisted run')
    return regular_db


def check_incompatible_store(app, root, cookie_db, env, real_team):
    binding = 'SightStorageIdentity'
    expected = (f'2\nsystem/{real_team}\nSight Safe Storage\nSight\n' if real_team else
                '2\nmock\nSight Development Safe Storage\nSight Development\n').encode()
    require((root / binding).read_bytes() == expected, 'Unexpected Chromium storage identity')
    run = str(uuid.uuid4()).upper()
    duplicate = root.parent / ('sight-storage-' + run)
    duplicate.mkdir(mode=0o700)
    try:
        copied = duplicate / cookie_db.relative_to(root)
        copied.parent.mkdir(parents=True, exist_ok=True)
        data = cookie_db.read_bytes()
        copied.write_bytes(data)
        canary = duplicate / 'canary'
        canary.write_bytes(b'preserve this fixture')
        marker = duplicate / binding
        for binding_bytes in (expected.replace(b'Sight', b'Other', 1), b'1' + expected[1:], None):
            if binding_bytes is None:
                marker.unlink()
            else:
                marker.write_bytes(binding_bytes)
            before = set(duplicate.rglob('*'))
            result = subprocess.run([app / 'Contents/MacOS/Sight'], capture_output=True, timeout=10,
                                    env={**env, 'SIGHT_CHROMIUM_STORAGE_RUN': run})
            require(result.returncode == os.EX_CONFIG and set(duplicate.rglob('*')) == before
                    and copied.read_bytes() == data and canary.read_bytes() == b'preserve this fixture'
                    and (binding_bytes is None or marker.read_bytes() == binding_bytes),
                    'Incompatible or missing binding did not preserve the existing storage')
    finally:
        if duplicate.exists():
            shutil.rmtree(duplicate)
    print('PASS incompatible, old-layout and unmarked cookie databases preserved, launch refused', flush=True)


def verify(args, root, controls, fixture, server, item_helper):
    env = {k: v for k, v in os.environ.items() if k not in (
        'SIGHT_CHROMIUM_QUALIFY_KEYCHAIN', 'SIGHT_CHROMIUM_QUALIFICATION_APP')}
    env.update(SIGHT_CHROMIUM_FIXTURE_PORT=str(server.server_port),
               SIGHT_CHROMIUM_STORAGE_RUN=root.name.removeprefix('sight-storage-'))
    if args.qualify_keychain:
        env['SIGHT_CHROMIUM_QUALIFY_KEYCHAIN'] = '1'

    def check_item(expected):
        if item_helper:
            # A timeout or an inconclusive OSStatus fails the real qualification.
            status = subprocess.run([item_helper], capture_output=True, timeout=8).returncode
            require(status == expected, 'Unexpected status from the Sight-only Keychain metadata check')

    # Install each sealed artifact at the same location, while the previous process is stopped.
    installed = controls.parent / args.app.name
    def install(source):
        if installed.exists():
            shutil.rmtree(installed)
        subprocess.run(['ditto', source, installed], check=True)
        require(bundle_metadata(source, args.qualify_keychain) == bundle_metadata(installed, args.qualify_keychain),
                'Installed bundle signature did not match the selected artifact')

    install(args.app)
    check_item(44)
    with launched(installed, controls, env, args.qualify_keychain) as control:
        baseline = visit(control, server, fixture, empty=True)
        control('zoom-in')
        zoomed = visit(control, server, fixture, write=True)
        require(zoomed > baseline, 'Regular site zoom did not increase')
        visit(control, server, fixture)  # Keep a read-only URL in the regular workspace before Quit.
        private_tab(control)
        private_scale = visit(control, server, fixture, private=True, empty=True)
        require(math.isclose(private_scale, baseline), 'Private tab inherited regular zoom')
        visit(control, server, fixture, private=True, write=True)
        close_private(control)
    regular_db = disk_check(root, fixture)
    check_item(0)
    real_team = bundle_metadata(installed, True)[2][0] if args.qualify_keychain else None
    check_incompatible_store(installed, root, regular_db, env, real_team)
    print('PASS regular encrypted HttpOnly row, private writes isolated on disk', flush=True)

    stages = [('relaunch', args.app)]
    if args.replacement:
        stages += [('replacement', args.replacement), ('rollback', args.app)]
    for label, bundle in stages:
        if label != 'relaunch':
            install(bundle)
        with launched(installed, controls, env, args.qualify_keychain) as control:
            regular_scale = visit(control, server, fixture)
            private_tab(control)
            private_scale = visit(control, server, fixture, private=True, empty=True)
            require(math.isclose(regular_scale / private_scale, zoomed / baseline),
                    f'Regular site zoom or the private default changed after {label}')
            close_private(control)
        disk_check(root, fixture)
        check_item(0)
        print(f'PASS {label}: original HttpOnly cookie, localStorage and site zoom restored; private session empty', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--replacement', type=Path)
    parser.add_argument('--qualify-keychain', action='store_true',
                        help='Only in a dedicated macOS test user, using two Developer ID signed StorageQualification.app builds')
    args = parser.parse_args()
    args.app = args.app.resolve(strict=True)
    first_version, first_hash, identity = bundle_metadata(args.app, args.qualify_keychain)
    if args.qualify_keychain:
        require(args.replacement is not None, 'Real Keychain qualification requires a replacement')
    if args.replacement:
        args.replacement = args.replacement.resolve(strict=True)
        version, code_hash, replacement_identity = bundle_metadata(args.replacement, args.qualify_keychain)
        require(code_hash != first_hash, 'Replacement is the same signed artifact')
        if args.qualify_keychain:
            require(identity == replacement_identity and version != first_version,
                    'Replacement requires a new version and the original designated requirement and Team ID')

    temp = Path(subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip()).resolve(strict=True)
    root = temp / ('sight-storage-' + str(uuid.uuid4()).upper())
    fixture = Fixture()
    with tempfile.TemporaryDirectory() as work, ThreadingHTTPServer(('127.0.0.1', 0), fixture.handler()) as server:
        controls = Path(work) / 'controls'
        subprocess.run(['xcrun', 'swiftc', Path(__file__).with_name('controls.swift'), '-o', controls], check=True)
        item_helper = None
        if args.qualify_keychain:
            item_helper = Path(work) / 'keychain-item'
            subprocess.run(['xcrun', 'swiftc', Path(__file__).with_name('keychain-item.swift'), '-o', item_helper],
                           check=True)
        root.mkdir(mode=0o700)
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            verify(args, root, controls, fixture, server, item_helper)
        finally:
            server.shutdown()
            shutil.rmtree(root)


if __name__ == '__main__':
    main()
