# SPDX-License-Identifier: MPL-2.0
"""Drive a disposable ChromiumStudy.app using Sight's native controls on an Apple silicon Mac."""

import argparse
import ctypes
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import math
import os
from pathlib import Path
import signal
import subprocess
import tempfile
from threading import Thread
import time
from urllib.parse import parse_qsl, urlsplit
from urllib.request import urlopen

PAGE = b"""<!doctype html><meta charset=utf-8><title>Field notes</title>
<style>body{margin:32px;font:18px system-ui;color:#22392d}input{font:inherit}a{display:block;width:max-content}</style>
<h1>Chromium field notes</h1><label>Field entry <input aria-label="Field entry"></label>
<a href="/sibling">Related notes</a> <a href="/private-sibling" target="_blank">Private notes</a>
<a href="http://127.0.0.1:OBSERVER_PORT/outside-link">Outside fixture</a>
<script>
const page=location.pathname.slice(1);
const previous=[document.cookie || 'empty',localStorage.getItem('marker') || 'empty'].join(',');
if (page==='regular' || page==='private') {
  document.cookie='mode='+page+'; path=/'; localStorage.setItem('marker',page);
}
document.title=page+' / '+previous;
function report(what) {
  fetch('/events?'+new URLSearchParams({page,what,previous,width:innerWidth,ratio:devicePixelRatio,
      engine:navigator.userAgent.includes('Chrome/')?'Chromium':'other'}));
}
report('load');
const external=new Image();
external.onload=()=>report('external-loaded');
external.onerror=()=>report('external-blocked');
external.src='http://127.0.0.1:OBSERVER_PORT/pixel.gif';
addEventListener('resize',()=>report('resize'));
addEventListener('keydown',event=>{if(event.key==='z')report('page-key')});
document.querySelector('input').addEventListener('input',event=>report(event.target.value));
</script>"""


def until(check, name, timeout=12):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        result = check()
        if result:
            return result
        time.sleep(0.1)
    raise AssertionError(f"Timed out waiting for {name}")


def engine_helpers(app, pid):
    """Restrict renderer signals to direct children inside this study bundle."""
    proc = ctypes.CDLL('/usr/lib/libproc.dylib')
    children = subprocess.run(['pgrep', '-P', str(pid)], capture_output=True, text=True)
    for child in map(int, children.stdout.split()):
        path = ctypes.create_string_buffer(4096)
        if proc.proc_pidpath(child, path, len(path)) <= 0:
            continue
        if not Path(os.fsdecode(path.value)).is_relative_to(app / 'Contents/Frameworks'):
            continue
        args = subprocess.run(['ps', '-p', str(child), '-o', 'args='], capture_output=True, text=True)
        yield child, args.stdout


def verify(app, controls, server, events, observer_port, observed):
    port = server.server_port
    base = f'http://127.0.0.1:{port}'
    env = {**os.environ, 'SIGHT_CHROMIUM_FIXTURE_PORT': str(port)}
    with subprocess.Popen([app / 'Contents/MacOS/Sight'], env=env) as sight:
        def control(action, value='', required=True):
            result = subprocess.run([controls, str(sight.pid), action, value], capture_output=True, text=True)
            if required:
                result.check_returncode()
            return result

        def present(identifier):
            return control('exists', identifier, required=False).returncode == 0

        def share_state(expected):
            until(lambda: control('menu-state', 'Share Page…').stdout.strip() == expected,
                  'Share Page ' + expected)

        def accessible_document():
            until(lambda: control('accessible-document', required=False).returncode == 0,
                  'Chromium web area and field in the native accessibility tree')

        def step(action, value, page, previous, what='load'):
            start = len(events)
            control(action, value)
            return until(lambda: next((e for e in events[start:] if e.get('page') == page
                         and e.get('what') == what and e.get('previous') == previous
                         and e.get('engine') == 'Chromium'), None), f'{action} → {page} {what} {previous}')

        def private():
            count = 1
            while present(f'tab-{count}'):
                count += 1
            control('private')
            until(lambda: present(f'tab-{count}'), 'new private tab')

        def close(index):
            control('close')
            until(lambda: not present(f'tab-{index}') and present('tab-0'), 'only the requested tab closed')

        try:
            until(lambda: present('address'), 'Sight address field')
            subprocess.run(['open', '-a', str(app)], check=True)
            control('standard-window')
            until(lambda: int(control('window-width').stdout) == 1280, 'standard test window')
            share_state('disabled')
            control('address', f'http://127.0.0.1:{observer_port}/outside')
            until(lambda: present('page-error'), 'off-fixture address rejection')
            share_state('disabled')
            first = step('address', base + '/regular', 'regular', 'empty,empty')
            until(lambda: present('chromium-page-alloy'), 'effective embedded Alloy runtime')
            accessible_document()
            share_state('enabled')
            control('menu-select', 'Share Page…')
            until(lambda: control('share-preview', required=False).returncode == 0,
                  'loopback address in the native share picker')
            control('dismiss-share')
            until(lambda: control('share-preview', required=False).returncode != 0, 'picker dismissed')
            root_arg = next(arg for _, args in engine_helpers(app, sight.pid) for arg in args.split()
                            if arg.startswith('--user-data-dir='))
            scratch = Path(root_arg.partition('=')[2])
            assert scratch.is_dir() and scratch.name.startswith('sight-chromium.')
            snapshot = until(lambda: next(scratch.glob('*/session.json'), None), 'regular workspace')

            def tab_id(page):
                def selected():
                    workspace = json.loads(snapshot.read_text())['session']['spaces'][0]
                    return next((t['metadata']['id'] for t in workspace['tabs']
                                 if t['metadata'].get('url') == base + '/' + page), None)
                return until(selected, 'saved tab ' + page)

            identity = tab_id('regular')
            marker = 'mode=regular,regular'
            control('background-link', 'Outside fixture')
            step('edit', 'outside-blocked', 'regular', 'empty,empty', what='outside-blocked')
            assert not present('tab-1') and observed == ['/control']
            control('background-link', 'Related notes')
            until(lambda: present('tab-1'), 'background link added a tab')
            step('edit', 'source-kept', 'regular', 'empty,empty', what='source-kept')
            step('press', 'tab-1', 'sibling', marker)
            close(1)
            accessible_document()
            step('address', base + '/second', 'second', marker)
            assert tab_id('second') == identity
            step('press', 'go-back', 'regular', marker)
            step('duplicate-tab', '', 'regular', marker)
            until(lambda: present('tab-1'), 'regular copy opened')
            close(1)
            accessible_document()
            step('press', 'go-forward', 'second', marker)
            before_resize = step('press', 'reload', 'second', marker)
            initial_window = int(control('window-width').stdout)
            width = max(640, initial_window - 160) if initial_window > 800 else 1280
            start = len(events)
            control('resize', str(width))
            until(lambda: any(e.get('page') == 'second' and e.get('what') == 'resize'
                              and e.get('width') != before_resize['width'] for e in events[start:]), 'Chromium content resized')
            step('edit', 'survey', 'second', marker, what='survey')
            print('PASS native host, stable tab ID, navigation history, reload, resize and keyboard input', flush=True)

            def zoom(action, page, matches):
                start = len(events)
                control(action)
                event = until(lambda: next((e for e in events[start:] if e.get('page') == page
                              and e.get('what') == 'resize' and matches(float(e['ratio']))), None),
                              f'{action} changed rendered scale on {page}')
                return event

            for command in ('Zoom In', 'Zoom Out', 'Actual Size'):
                assert control('menu-state', command).stdout.strip() == 'enabled', command
            default_ratio = float(first['ratio'])
            regular_zoom = zoom('zoom-in', 'second', lambda ratio: ratio > default_ratio)
            actual = zoom('zoom-out', 'second', lambda ratio: math.isclose(ratio, default_ratio))
            assert int(regular_zoom['width']) < int(actual['width'])
            regular_ratio = float(zoom('zoom-in', 'second', lambda r: r > default_ratio)['ratio'])
            same_site = step('address', base + '/zoomed', 'zoomed', marker)
            assert math.isclose(float(same_site['ratio']), regular_ratio)

            private()
            private_load = step('address', base + '/private', 'private', 'empty,empty')
            share_state('disabled')
            assert math.isclose(float(private_load['ratio']), default_ratio)
            step('duplicate-tab', '', 'private', 'mode=private,private')
            until(lambda: present('tab-2'), 'private copy opened')
            close(2)
            accessible_document()
            print('PASS native Duplicate Tab preserved source history and private cookie and local storage', flush=True)
            step('foreground-link', 'Private notes', 'private-sibling', 'mode=private,private')
            until(lambda: present('tab-2'), 'foreground link added a private tab')
            step('edit', 'private-focus', 'private-sibling', 'mode=private,private', what='private-focus')
            close(2)
            accessible_document()
            print('PASS background link kept its source, private foreground link shared its source context, '
                  'and off-fixture click opened no tab', flush=True)
            private_ratio = float(zoom('zoom-out', 'private', lambda r: r < default_ratio)['ratio'])
            control('press', 'tab-0')
            zoom('actual-size', 'zoomed', lambda r: math.isclose(r, default_ratio))
            zoom('zoom-in', 'zoomed', lambda r: math.isclose(r, regular_ratio))
            control('press', 'tab-1')
            control('recent-forward')
            until(lambda: present('recent-tab-switcher'), 'held Control-Tab chooser')
            control('find-escape')
            control('recent-release')
            until(lambda: control('address-is', base + '/private', required=False).returncode == 0,
                  'cancel kept the private page')
            for destination, control_key in [('/zoomed', ''), ('/private', 'remapped')]:
                control('recent-forward')
                control('recent-release', control_key)
                until(lambda: control('address-is', base + destination, required=False).returncode == 0,
                      'Control-Tab committed ' + destination)
                start = len(events)
                control('page-key')
                until(lambda: any(e.get('page') == destination[1:] and e.get('what') == 'page-key'
                                  for e in events[start:]), 'keyboard focus followed Control-Tab')
            print('PASS Control-Tab cancellation, activation and page keyboard focus', flush=True)
            existing = step('press', 'reload', 'private', 'mode=private,private')
            assert math.isclose(float(existing['ratio']), private_ratio)
            assert present('chromium-page-alloy')
            for page in ('regular', 'private'):
                until(lambda: any(e.get('page') == page and e.get('what') == 'external-blocked'
                                  for e in events), 'off-fixture image rejection in ' + page)
            assert observed == ['/control']
            private()
            shared = step('address', base + '/read-private', 'read-private', 'mode=private,private')
            assert math.isclose(float(shared['ratio']), private_ratio)
            close(2)
            accessible_document()
            close(1)
            accessible_document()
            private()
            fresh = step('address', base + '/fresh-private', 'fresh-private', 'empty,empty')
            assert math.isclose(float(fresh['ratio']), default_ratio)
            close(1)
            restored = step('press', 'go-back', 'second', marker)
            assert math.isclose(float(restored['ratio']), regular_ratio)
            reset = zoom('actual-size', 'second', lambda ratio: math.isclose(ratio, default_ratio))
            assert int(reset['width']) == int(actual['width'])
            print(f"PASS native page zoom: scale {default_ratio:g} → {regular_ratio:g}, CSS width "
                  f"{actual['width']} → {regular_zoom['width']} → {reset['width']} after Actual Size; "
                  f"private scale {private_ratio:g} → {float(fresh['ratio']):g} after last close", flush=True)
            assert all(b'private' not in path.read_bytes() for path in snapshot.parent.glob('*.json'))
            print('PASS two private tabs shared a session, last close disposed it, regular data stayed separate', flush=True)

            renderers = [pid for pid, args in engine_helpers(app, sight.pid) if '--type=renderer' in args.split()]
            assert renderers
            for pid in renderers:
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            until(lambda: present('page-error'), 'renderer termination in native chrome')
            share_state('disabled')
            step('press', 'reload', 'second', marker)
            assert tab_id('second') == identity
            until(lambda: not present('page-error'), 'renderer recovered')
            share_state('enabled')
            control('quit')
            assert sight.wait(timeout=12) == 0 and not scratch.exists()
            print('PASS renderer recovery, regular state retention and clean disposal at Quit', flush=True)
        finally:
            if sight.poll() is None:
                sight.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    events = []
    observed = []

    class Observer(BaseHTTPRequestHandler):
        def do_GET(self):
            observed.append(self.path)
            self.send_response(200)
            self.send_header('Content-Type', 'image/gif')
            self.end_headers()
            self.wfile.write(bytes.fromhex('47494638396101000100800000000000ffffff21f90401000000002c'
                                          '00000000010001000002024401003b'))

        def log_message(self, *args):
            pass

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            url = urlsplit(self.path)
            if url.path == '/events':
                events.append(dict(parse_qsl(url.query)))
            self.send_response(200)
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.end_headers()
            if url.path not in ('/events', '/favicon.ico'):
                self.wfile.write(PAGE.replace(b'OBSERVER_PORT', str(observer.server_port).encode()))

        def log_message(self, *args):
            pass

    with tempfile.TemporaryDirectory() as work, ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server, \
            ThreadingHTTPServer(('127.0.0.1', 0), Observer) as observer:
        controls = Path(work) / 'controls'
        subprocess.run(['xcrun', 'swiftc', Path(__file__).with_name('controls.swift'), '-o', controls], check=True)
        Thread(target=server.serve_forever, daemon=True).start()
        Thread(target=observer.serve_forever, daemon=True).start()
        try:
            with urlopen(f'http://127.0.0.1:{observer.server_port}/control', timeout=2) as probe:
                assert probe.read().startswith(b'GIF89a')
            verify(args.app.resolve(strict=True), controls, server, events, observer.server_port, observed)
        finally:
            server.shutdown()
            observer.shutdown()


if __name__ == '__main__':
    main()
