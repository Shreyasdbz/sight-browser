# SPDX-License-Identifier: MPL-2.0
"""Exercise Chromium attachment downloads through Sight's native macOS save sheet."""

import argparse
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
from threading import Event, Thread
import time
import uuid

from check import engine_helpers, until
from download_retention import inspect_retention


def require(value, message):
    if not value:
        raise AssertionError(message)


class Attachment:
    def __init__(self, name, mode='regular', slow=False, delayed=False):
        self.name = name
        self.mode = mode
        self.slow = slow
        self.delayed = delayed
        self.data = (name.encode() + bytes(range(256))) * (20000 if slow else 40)
        self.started = Event()
        self.headers = Event()
        self.finish = Event()
        self.requests = []
        self.suggested = name + '.sightfixture'


class Fixture:
    def __init__(self):
        self.cookies = {key: uuid.uuid4().hex for key in ['regular', 'private']}
        self.private_marker = uuid.uuid4().hex
        self.regular_marker = uuid.uuid4().hex
        self.issue_cookies = True
        self.redirect_requests = []
        self.restart_cookies = []
        self.extension = 'sdl' + uuid.uuid4().hex[:10]
        self.pages = set()
        self.focused = ''
        self.entered = set()
        self.files = {entry.name: entry for entry in [
            Attachment('approved'), Attachment('declined'), Attachment('duplicate'),
            Attachment('interrupted', slow=True), Attachment('collision', slow=True),
            Attachment('missing-folder', slow=True),
            Attachment('delayed', delayed=True), Attachment('private-save', 'private'),
            Attachment('private-transfer', 'private', slow=True),
        ]}
        for entry in self.files.values():
            entry.suggested = entry.name + '.' + self.extension
            if entry.mode == 'private':
                entry.suggested = self.private_marker + '-' + entry.suggested

    def handler(self):
        fixture = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path.startswith('/page/'):
                    mode = self.path.removeprefix('/page/').removeprefix(fixture.private_marker + '/')
                    fixture.pages.add(mode)
                    self.send_response(200)
                    self.send_header('Content-Type', 'text/html; charset=utf-8')
                    self.send_header('Cache-Control', 'no-store')
                    if mode == 'restart':
                        fixture.restart_cookies.append(self.headers.get('Cookie') == 'session=' + fixture.cookies['regular'])
                    if mode in fixture.cookies and fixture.issue_cookies:
                        self.send_header('Set-Cookie', f'session={fixture.cookies[mode]}; HttpOnly; Path=/; SameSite=Strict; Max-Age=3600')
                    self.end_headers()
                    marker = fixture.private_marker if mode == 'private' else fixture.regular_marker
                    links = ''.join(f'<p><a tabindex="0" data-file="{name}" '
                                    f'href="/{"redirect" if name == "approved" else "attachment"}/{marker}/{name}">'
                                    f'Save {name}</a></p>'
                                    for name, file in fixture.files.items() if mode == file.mode)
                    self.wfile.write(f'<!doctype html><title>Download fixture {mode}</title><h1>{mode} fixture</h1>{links}'.encode())
                    self.wfile.write(b'''<script>
addEventListener("focusin", e => navigator.sendBeacon("/focus/" + (e.target.dataset.file || "")));
addEventListener("keydown", e => {
  if (e.key === "Enter" && e.isTrusted && e.target.dataset.file)
    navigator.sendBeacon("/enter/" + e.target.dataset.file);
});
</script>''')
                    return
                if self.path == f'/redirect/{fixture.regular_marker}/approved':
                    fixture.redirect_requests.append(self.headers.get('Cookie') == 'session=' + fixture.cookies['regular'])
                    self.send_response(302)
                    self.send_header('Location', f'/attachment/{fixture.regular_marker}/approved')
                    self.send_header('Cache-Control', 'no-store')
                    self.end_headers()
                    return
                parts = self.path.split('/')
                file = fixture.files.get(parts[3]) if len(parts) == 4 and parts[1] == 'attachment' else None
                if file and parts[2] != (fixture.private_marker if file.mode == 'private' else fixture.regular_marker):
                    file = None
                if not file:
                    self.send_error(404)
                    return
                authorized = self.headers.get('Cookie') == 'session=' + fixture.cookies[file.mode]
                file.requests.append(authorized)
                file.started.set()
                if not authorized:
                    self.send_error(403)
                    return
                if file.delayed:
                    file.headers.wait(40)
                self.send_response(200)
                self.send_header('Content-Type', 'application/octet-stream')
                self.send_header('Content-Disposition', f'attachment; filename="{file.suggested}"')
                if file.name != 'missing-folder':
                    self.send_header('Content-Length', str(len(file.data)))
                self.send_header('Cache-Control', 'no-store')
                self.end_headers()
                try:
                    if file.slow:
                        self.wfile.write(file.data[:512 * 1024])
                        self.wfile.flush()
                        file.finish.wait(45)
                        self.wfile.write(file.data[512 * 1024:])
                    else:
                        self.wfile.write(file.data)
                except (BrokenPipeError, ConnectionResetError):
                    pass

            def do_POST(self):
                if self.path.startswith('/focus/'):
                    fixture.focused = self.path.removeprefix('/focus/')
                elif self.path.startswith('/enter/'):
                    fixture.entered.add(self.path.removeprefix('/enter/'))
                self.send_response(204)
                self.end_headers()

            def log_message(self, *args):
                pass

        return Handler


@contextmanager
def document_viewer(root, controls, extension):
    app = root / 'FixtureViewer.app'
    contents = app / 'Contents'
    (contents / 'MacOS').mkdir(parents=True)
    shutil.copy2(controls, contents / 'MacOS/Viewer')
    identifier = 'org.sightbrowser.downloadfixture.' + extension
    with (contents / 'Info.plist').open('wb') as file:
        plistlib.dump({
            'CFBundlePackageType': 'APPL', 'CFBundleIdentifier': identifier,
            'CFBundleName': 'Download Fixture Viewer', 'CFBundleExecutable': 'Viewer',
            'CFBundleVersion': '1', 'CFBundleShortVersionString': '1.0',
            'CFBundleDocumentTypes': [{'CFBundleTypeName': 'Synthetic download', 'CFBundleTypeRole': 'Viewer',
                                       'CFBundleTypeExtensions': [extension], 'LSHandlerRank': 'Owner', 'LSItemContentTypes': [identifier + '.data']}],
            'UTExportedTypeDeclarations': [{'UTTypeIdentifier': identifier + '.data', 'UTTypeConformsTo': ['public.data'],
                'UTTypeTagSpecification': {'public.filename-extension': [extension]}}],
        }, file)
    subprocess.run(['codesign', '-s', '-', app], check=True, capture_output=True)
    register = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
    subprocess.run([register, '-f', app], check=True, capture_output=True)
    try:
        yield
    finally:
        subprocess.run([register, '-u', app], check=True, capture_output=True)


def journey(app, controls, directory, server, fixture, profile, force_exit):
    base = f'http://127.0.0.1:{server.server_port}'
    env = {**os.environ, 'SIGHT_CHROMIUM_FIXTURE_PORT': str(server.server_port),
           'SIGHT_DOWNLOAD_TEST_DIR': str(directory)}
    env['SIGHT_CHROMIUM_STORAGE_RUN'] = profile.name.removeprefix('sight-storage-')
    env.pop('SIGHT_CHROMIUM_QUALIFY_KEYCHAIN', None)
    temp = Path(subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip())
    parent = temp / 'org.sightbrowser.chromium-downloads'
    prior = set(parent.glob('*'))
    with subprocess.Popen([app / 'Contents/MacOS/Sight'], env=env) as sight:
        def control(action, value='', required=True, folder=None):
            input_env = {**env, 'SIGHT_DOWNLOAD_TEST_DIR': str(folder)} if folder else env
            result = subprocess.run([controls, str(sight.pid), action, value], env=input_env, capture_output=True,
                                    text=True, timeout=10)
            if required:
                require(result.returncode == 0, 'Native control unavailable: ' + action)
            return result

        def has(action, value=''):
            return control(action, value, required=False).returncode == 0

        def visible(text):
            return has('download-text', text)

        def page(mode):
            prefix = fixture.private_marker + '/' if mode == 'private' else ''
            control('address', base + '/page/' + prefix + mode)
            until(lambda: mode in fixture.pages and visible(mode + ' fixture'), 'fixture loaded: ' + mode)

        def start(name):
            control('download-link', 'Save ' + name)
            item = fixture.files[name]
            require(item.started.wait(8) and item.requests == [True], 'Expected one originating authenticated request: ' + name)
            return item

        def picker():
            until(lambda: has('download-panel'), 'native save sheet')

        def done_choosing():
            until(lambda: not has('download-panel'), 'save sheet dismissed')

        def choose(name):
            picker()
            control('download-destination', name)

        def status(text):
            until(lambda: visible(text), 'Downloads status: ' + text)

        def row(name, state):
            until(lambda: has('download-row', name + '\n' + state), 'download row status: ' + state)

        def show(action='downloads'):
            if action == 'toolbar':
                control('press', 'downloads')
            else:
                control('downloads')
            until(lambda: has('download-popover'), 'native Downloads popover')

        def hide():
            control('downloads')
            until(lambda: not has('download-popover'), 'Downloads dismissed')

        def clean_staging():
            until(lambda: not any(scratch.iterdir()), 'synthetic download staging removed')

        def file_at(name, item):
            path = directory / name
            until(lambda: path.is_file() and path.read_bytes() == item.data, 'published exact bytes: ' + name)
            def attribute(name):
                return bytes.fromhex(subprocess.check_output(['xattr', '-px', name, path], text=True))
            flags = attribute('com.apple.quarantine')
            require(int(flags.split(b';', 1)[0], 16) & 1 and has('download-quarantine', str(path)),
                    'Saved file lacks web-download quarantine')
            if item.mode == 'private':
                attributes = subprocess.check_output(['xattr', path], text=True).splitlines()
                require(all(base.encode() not in attribute(attr) for attr in attributes),
                        'Private fixture origin in saved file metadata')
            return path

        try:
            until(lambda: has('exists', 'address'), 'Sight window')
            owned = set(parent.glob('*')) - prior
            require(len(owned) == 1, 'Expected one new per-process Chromium download directory')
            scratch = owned.pop()
            require(scratch.name == str(uuid.UUID(scratch.name)).upper() and scratch.stat().st_mode & 0o777 == 0o700,
                    'Expected a private download directory for this process')
            control('download-activate')
            page('regular')
            probe = directory / ('positive-control.' + fixture.extension)
            probe.touch()
            until(lambda: has('download-handler', str(probe)), 'fixture viewer selected by LaunchServices')
            subprocess.run(['open', '-g', probe], check=True)
            marker = directory / 'open-observed'
            until(marker.exists, 'positive document-open event')
            marker.unlink()
            control('download-activate')
            until(lambda: control('menu-state', 'Downloads').stdout.strip() == 'enabled', 'enabled Browser > Downloads')
            show('toolbar')
            status('No downloads in this session.')
            hide()

            approved = start('approved')
            chosen = 'chosen.' + fixture.extension
            choose(chosen)
            done_choosing()
            file_at(chosen, approved)
            clean_staging()
            show()
            status('Saved')
            hide()
            print('PASS authenticated original request, explicit native destination, exact bytes, quarantine and Downloads shortcut', flush=True)

            declined = start('declined')
            picker()
            require(not (directory / declined.suggested).exists(), 'Unapproved attachment appeared at the destination')
            print('Pre-approval files in this process’s private scratch: ' + str(len(list(scratch.iterdir()))), flush=True)
            control('download-panel-button', 'Cancel')
            done_choosing()
            clean_staging()
            show()
            status('Cancelled')
            hide()
            require(not (directory / declined.suggested).exists(), 'Picker cancellation created a file')

            duplicate = directory / 'existing.sightfixture'
            duplicate.write_bytes(b'keep the existing file')
            start('duplicate')
            picker()
            control('download-destination', duplicate.name, required=False)
            until(lambda: has('download-panel-button', 'Replace'), 'native replace decision')
            done_choosing()
            show()
            status('Could not save')
            hide()
            require(duplicate.read_bytes() == b'keep the existing file', 'An existing file was overwritten')
            clean_staging()

            interrupted = start('interrupted')
            choose(interrupted.suggested)
            done_choosing()
            show()
            def progressing():
                result = control('download-progress', required=False)
                return result.returncode == 0 and 0 < float(result.stdout) < 1
            until(progressing, 'partial native progress')
            control('download-button', 'Cancel ' + interrupted.suggested)
            status('Cancelled')
            hide()
            interrupted.finish.set()
            clean_staging()
            require(not (directory / interrupted.suggested).exists(), 'Cancelled transfer published a file')

            collision = start('collision')
            choose(collision.suggested)
            done_choosing()
            until(lambda: any(scratch.iterdir()), 'engine staging active')
            collision_path = directory / collision.suggested
            collision_path.write_bytes(b'another owner won the destination')
            collision.finish.set()
            clean_staging()
            require(collision_path.read_bytes() == b'another owner won the destination', 'A racing file was overwritten')
            show()
            row(collision.suggested, 'Could not save')
            hide()

            missing = start('missing-folder')
            picker()
            folder = directory / ('sight-download-fixture-' + uuid.uuid4().hex)
            folder.mkdir(mode=0o700)
            control('download-destination', missing.suggested, folder=folder)
            done_choosing()
            show()
            row(missing.suggested, 'Downloading')
            folder.rmdir()
            missing.finish.set()
            row(missing.suggested, 'Could not save')
            hide()
            clean_staging()
            require(not folder.exists(), 'Failed publication recreated a missing destination')
            print('PASS picker and transfer cancellation, observed partial progress, existing file and destination race preserved', flush=True)

            delayed = start('delayed')
            control('new-tab')
            until(lambda: has('exists', 'tab-1'), 'new foreground tab')
            page('foreground')
            delayed.headers.set()
            time.sleep(1)
            show()
            require(not has('download-panel') and not visible(delayed.suggested), 'Background response interrupted foreground')
            hide()
            control('close')
            until(lambda: not has('exists', 'tab-1'), 'back at original tab')

            control('private')
            until(lambda: has('exists', 'tab-1'), 'new private tab')
            page('private')
            show()
            status('No downloads in this session.')
            hide()
            private = start('private-save')
            choose(private.suggested)
            done_choosing()
            file_at(private.suggested, private)
            active = fixture.files['private-transfer']
            for _ in range(14):
                control('download-tab')
                time.sleep(.12)
                if fixture.focused == active.name:
                    break
            require(fixture.focused == active.name, 'Tab did not focus the second private link')
            control('download-enter')
            require(active.started.wait(8) and active.requests == [True], 'Keyboard-activated private request missing')
            until(lambda: active.name in fixture.entered, 'trusted Enter on the focused private link')
            choose(active.suggested)
            done_choosing()
            show()
            until(progressing, 'private transfer in progress')
            hide()
            control('close')
            until(lambda: not has('exists', 'tab-1'), 'last private tab closed')
            active.finish.set()
            clean_staging()
            require(not (directory / active.suggested).exists(), 'Private teardown published an unfinished file')
            show()
            require(not visible(private.suggested) and not visible(active.suggested), 'Private history exposed in regular mode')
            hide()
            control('private')
            until(lambda: has('exists', 'tab-1'), 'fresh private tab')
            show()
            status('No downloads in this session.')
            hide()
            file_at(private.suggested, private)
            require(all(item.requests == [True] for item in fixture.files.values()), 'A download request was replayed')
            require(not marker.exists(), 'The OS opened a downloaded fixture automatically')
            print('PASS registered default viewer received only the positive-control open', flush=True)
            print('PASS delayed background attachment, separate private list, last-private-close cleanup and selected private file retention', flush=True)
            require(fixture.redirect_requests == [True], 'Expected one authenticated redirect')
            if force_exit:
                control('close')  # Return to the regular tab from the fresh private session.
                until(lambda: not has('exists', 'tab-1'), 'return to regular tab before interruption')
                item = Attachment('crash', slow=True)
                fixture.files[item.name] = item
                fixture.pages.discard('regular')
                page('regular')
                until(lambda: visible('Save crash'), 'interruption fixture link')
                start(item.name)
                choose(item.suggested)
                done_choosing()
                show()
                until(progressing, 'partial transfer before forced exit')
                helpers = [pid for pid, _ in engine_helpers(app, sight.pid)]
                sight.kill()
                require(sight.wait(timeout=12) == -9, 'Expected forced fixture exit')
                def helpers_stopped():
                    if not helpers:
                        return True
                    processes = subprocess.run(['ps', '-p', ','.join(map(str, helpers)), '-o', 'comm='],
                                               capture_output=True, text=True)
                    return str(app / 'Contents/Frameworks') not in processes.stdout
                until(helpers_stopped, 'fixture helpers to exit')
                require(not (directory / item.suggested).exists(), 'Interrupted destination was published')
            else:
                control('quit')
                require(sight.wait(timeout=12) == 0, 'Sight did not quit normally')
                require(not scratch.exists(), 'Process download directory survived Quit')
            require(any(profile.glob('Workspace-*/session.json')), 'Missing retained workspace')
            stage = 'After forced exit' if force_exit else 'After Quit'
            return inspect_retention(profile, base, fixture, stage, after_crash=force_exit), scratch
        finally:
            for item in fixture.files.values():
                item.headers.set()
                item.finish.set()
            if sight.poll() is None:
                try:
                    control('quit', required=False)
                    sight.wait(timeout=6)
                except subprocess.TimeoutExpired:
                    sight.kill()


def restart(app, controls, directory, server, fixture, profile):
    base = f'http://127.0.0.1:{server.server_port}'
    env = {**os.environ, 'SIGHT_CHROMIUM_FIXTURE_PORT': str(server.server_port),
           'SIGHT_CHROMIUM_STORAGE_RUN': profile.name.removeprefix('sight-storage-')}
    env.pop('SIGHT_CHROMIUM_QUALIFY_KEYCHAIN', None)
    fixture.issue_cookies = False  # Restored tabs must not reissue the original persistent cookie.
    with subprocess.Popen([app / 'Contents/MacOS/Sight'], env=env) as sight:
        def control(action, value=''):
            return subprocess.run([controls, str(sight.pid), action, value], env=env, capture_output=True,
                                  timeout=10).returncode == 0
        try:
            until(lambda: control('exists', 'address'), 'relaunch address field')
            require(control('download-activate'), 'Could not activate the relaunched study')
            require(control('address', base + '/page/restart'), 'Could not navigate after relaunch')
            until(lambda: fixture.restart_cookies, 'relaunch cookie check')
            require(fixture.restart_cookies == [True], 'Lost regular cookie')
            until(lambda: control('download-text', 'restart fixture'), 'relaunch document visible')
            require(control('press', 'downloads'), 'Could not open Downloads after relaunch')
            until(lambda: control('download-text', 'No downloads in this session.'), 'empty relaunched Downloads')
            require(control('quit') and sight.wait(timeout=15) == 0, 'Relaunched app failed to quit')
        finally:
            if sight.poll() is None:
                sight.kill()
    if 'crash' in fixture.files:
        require(not (directory / fixture.files['crash'].suggested).exists(), 'Recovery published a partial download')
    saved = [('approved', 'chosen.' + fixture.extension), ('private-save', fixture.files['private-save'].suggested)]
    for item, name in saved:
        require((directory / name).read_bytes() == fixture.files[item].data, 'Explicitly saved file changed')
    return inspect_retention(profile, base, fixture, 'After relaunch and Quit')


def study_bundle(value):
    app = Path(value).resolve(strict=True)
    with (app / 'Contents/Info.plist').open('rb') as f:
        require(app.name == 'ChromiumStudy.app' and plistlib.load(f)['CFBundleIdentifier'] == 'org.sightbrowser.ChromiumStudy',
                'Use the mock Chromium study bundle')
    return app


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=study_bundle)
    parser.add_argument('--relaunch-with', type=study_bundle, help='Upgrade the fixture profile with this study build')
    parser.add_argument('--force-exit', action='store_true', help='Kill the fixture app during a partial transfer')
    parser.add_argument('--require-session-only', action='store_true', help='Fail on persistent download records')
    args = parser.parse_args()
    fixture = Fixture()
    # LaunchServices excludes viewers installed in Darwin's temporary directory from automatic file opening.
    # The mode-0700 temporary directory here lets the unique test type resolve normally without changing defaults.
    with tempfile.TemporaryDirectory(prefix='sight-download-fixture-', dir='/Users/Shared') as work, \
            ThreadingHTTPServer(('127.0.0.1', 0), fixture.handler()) as server:
        root = Path(work).resolve()
        controls = root / 'controls'
        subprocess.run(['xcrun', 'swiftc', Path(__file__).with_name('controls.swift'), '-o', controls], check=True)
        Thread(target=server.serve_forever, daemon=True).start()
        temp = Path(subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip()).resolve()
        profile = temp / ('sight-storage-' + str(uuid.uuid4()).upper())
        profile.mkdir(mode=0o700)
        try:
            with document_viewer(root, controls, fixture.extension):
                first, scratch = journey(args.app, controls, root, server, fixture, profile, args.force_exit)
                second = restart(args.relaunch_with or args.app, controls, root, server, fixture, profile)
                require(not scratch.exists(), 'Relaunch left the original process scratch directory')
                if args.require_session_only:
                    if args.relaunch_with in (None, args.app) and not args.force_exit:
                        first.require_session_only('After Quit')
                    second.require_session_only('After relaunch and Quit')
        finally:
            server.shutdown()
            shutil.rmtree(profile)


if __name__ == '__main__':
    main()
