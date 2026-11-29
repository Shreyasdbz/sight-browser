# SPDX-License-Identifier: MPL-2.0
"""Serve deterministic loopback pages and an optional untrusted TLS fixture."""

import argparse
import base64
from collections import Counter, defaultdict
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import json
import re
import socket
import ssl
from threading import Lock, Thread
from time import sleep


class Handler(SimpleHTTPRequestHandler):
    """Handle explicitly scoped redirects before falling back to static fixtures."""

    retired_archives = set()
    archive_route = re.compile(r"/archive-test/([0-9a-f]{32})/(page|theme\.css|figure\.svg|retire)")
    address_requests = set()
    history_requests = set()
    history_lock = Lock()
    tracker_counts = defaultdict(Counter)
    tracker_lock = Lock()
    tracker_route = re.compile(
        r"/tracker-test/([0-9a-f]{32})/(page|counts|first|listed|script|unlisted|redirect-a|redirect-b)"
    )

    pin_icon_route = re.compile(r"/pin-icon-test/([0-9a-f]{32})/(page|icon|redirect|target|oversize|counts)")
    pin_icon_targets = Counter()
    pin_lock = Lock()

    def pin_icon(self, case, action):
        # Only an anonymous, referrer-free fetch can obtain the synthetic icon.
        mime = "image/png"
        if action == "page":
            self.send_response(200)
            self.send_header("Set-Cookie", f"pin_fixture=yes; Path=/pin-icon-test/{case}/")
            mime, body = "text/html", b"<title>Icon fixture</title>"
        elif action == "redirect":
            self.send_response(302)
            self.send_header("Location", "target")
            self.end_headers()
            return
        elif action == "counts":
            with self.pin_lock:
                body = str(self.pin_icon_targets[case]).encode()
            self.send_response(200)
            mime = "text/plain"
        else:
            if action == "target" and self.headers.get("Sec-Fetch-Dest") != "image":
                with self.pin_lock:
                    self.pin_icon_targets[case] += 1
            if self.headers.get("Cookie") or self.headers.get("Referer"):
                self.send_error(403)
                return
            self.send_response(200)
            body = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMInRkKAAKKAUTzptazAAAAAElFTkSuQmCC")
            if action == "oversize":
                body += b" " * (128 * 1024)
        self.send_header("Content-Type", mime)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    asset_revision = 0
    asset_lock = Lock()
    reload_route = re.compile(r"/reload-test/[0-9a-f]{32}/(first|second|asset\.js)")

    def reload_fixture(self, name):
        """Two independent documents share one fresh, long-lived script URL."""
        if name != "asset.js":
            self.send_html(f'<title>{name}</title><script src="asset.js"></script>'.encode())
            return
        with self.asset_lock:
            Handler.asset_revision += 1
            body = f'document.title += " revision {Handler.asset_revision}";'.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/javascript")
        self.send_header("Cache-Control", "public, max-age=86400")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        """Serve a fixture or redirect to the second fixture."""
        if match := self.reload_route.fullmatch(self.path):
            self.reload_fixture(match[1])
            return
        if match := self.pin_icon_route.fullmatch(self.path):
            self.pin_icon(*match.groups())
            return
        if match := self.archive_route.fullmatch(self.path):
            self.archive_fixture(*match.groups())
        elif match := self.tracker_route.fullmatch(self.path):
            self.tracker_fixture(*match.groups())
        elif self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/second.html")
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif self.path.startswith("/address-candidate?"):
            with self.history_lock:
                self.address_requests.add(self.path.partition("?")[2])
            self.send_html(b"<title>Address candidate</title>")
        elif self.path.startswith("/address-visited?"):
            with self.history_lock:
                visited = self.path.partition("?")[2] in self.address_requests
            self.send_html(b"yes" if visited else b"no")
        elif self.path.startswith("/slow-history?"):
            with self.history_lock:
                repeat = self.path in self.history_requests
                self.history_requests.add(self.path)
            if repeat:
                sleep(4)
                self.send_html(b"<title>History Fixture</title>")
            else:
                self.send_html(b"<title>History Fixture</title><h1>History fixture</h1>", stream=True)
        elif self.path == "/slow-with-frame":
            self.send_html(
                b"<title>Slow Frame Host</title><a href='#place'>Jump</a>"
                b"<h1 id='place'>Destination</h1><iframe src='/slow-frame'></iframe>"
            )
        elif self.path == "/history-without-gesture":
            self.send_html(
                b"<title>Automatic History</title>"
                b"<script>history.pushState(null, '', '?automatic');</script>"
            )
        elif self.path == "/slow-frame":
            sleep(4)
            self.send_html(b"<title>Slow Frame</title>")
        elif self.path == "/download-auth":
            body = b"<title>Download Fixture</title><a href='/fixture-download'>Get file</a>"
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Set-Cookie", "sight_download=allowed; Path=/; HttpOnly")
            self.end_headers()
            self.wfile.write(body)
        elif self.path in ("/fixture-download", "/fixture-download?slow"):
            if "sight_download=allowed" not in self.headers.get("Cookie", "").split("; "):
                self.send_error(403)
                return
            if self.path.endswith("?slow"):
                sleep(4)
            body = b"Sight synthetic download\n"
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", 'attachment; filename="fixture.txt"')
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            super().do_GET()

    def do_POST(self):
        """Retire an archive fixture or count a synthetic tracker beacon."""
        archive = self.archive_route.fullmatch(self.path)
        if archive and archive[2] == "retire":
            with self.history_lock:
                self.retired_archives.add(archive[1])
            self.send_response(204)
            self.end_headers()
            return
        match = re.fullmatch(r"/tracker-test/([0-9a-f]{32})/exit", self.path)
        if not match:
            self.send_error(404)
            return
        with self.tracker_lock:
            self.tracker_counts[match[1]]["exit"] += 1
        self.send_response(204)
        self.end_headers()

    def archive_fixture(self, run, resource):
        """Give each archive a unique, uncached set of resources that the test can take offline."""
        with self.history_lock:
            retired = run in self.retired_archives
        if retired or resource == "retire":
            self.send_error(410)
            return
        if resource == "page":
            self.send_html(b'<!doctype html><meta charset="utf-8"><title>Archive notebook</title>'
                           b'<link rel="stylesheet" href="theme.css"><h1>Field notes from the orchard</h1>'
                           b'<img alt="Green figure" src="figure.svg">')
            return
        if resource == "theme.css":
            body = b"h1 { color: rgb(31, 81, 47); }"
            mime = "text/css"
        else:
            body = b'<svg xmlns="http://www.w3.org/2000/svg" width="37" height="19"><rect width="37" height="19" fill="green"/></svg>'
            mime = "image/svg+xml"
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def tracker_fixture(self, run, action):
        """Count only this synthetic page's requests; each test starts a fresh random run."""
        path = f"/tracker-test/{run}"
        site_a = f"http://127.0.0.1:8765{path}/page"
        site_b = f"http://[::1]:8765{path}/page"
        if action.startswith("redirect-"):
            self.send_response(302)
            self.send_header("Location", site_a if action == "redirect-a" else site_b)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        with self.tracker_lock:
            counts = self.tracker_counts[run]
            if action != "counts":
                counts[action] += 1
            snapshot = {key: counts[key] for key in ("page", "first", "listed", "script", "unlisted", "exit")}
        if action == "page":
            self.send_html(f"""<!doctype html><title>Tracker fixture</title>
                <script src="http://localhost:8765{path}/script"></script>
                <a id="site-a" href="{site_a}">Site A</a><a id="site-b" href="{site_b}">Site B</a>
                <img src="{path}/first" alt="">
                <img src="http://localhost:8765{path}/listed" alt="">
                <img src="http://[::1]:8765{path}/unlisted" alt="">""".encode())
            return
        if action == "counts":
            body = json.dumps(snapshot).encode()
            content_type = "application/json"
        elif action == "script":
            body = b"window.trackerFixtureScriptRan = true;"
            content_type = "application/javascript"
        else:
            body = b'<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"></svg>'
            content_type = "image/svg+xml"
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_html(self, body, stream=False):
        """Send an uncached fixture response."""
        tail = b"</html>" if stream else b""
        if stream:
            body += b" " * 4096
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body) + len(tail)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            self.wfile.write(body)
            if stream:
                self.wfile.flush()
                sleep(6)
                self.wfile.write(tail)
        except BrokenPipeError:
            pass


def main():
    """Start HTTP on 8765 and, if a test certificate is provided, TLS on 8766."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tls-cert")
    parser.add_argument("--tls-key")
    args = parser.parse_args()
    if bool(args.tls_cert) != bool(args.tls_key):
        parser.error("provide both --tls-cert and --tls-key")
    fixtures = Path(__file__).resolve().parents[1] / "testing" / "fixtures"
    handler = partial(Handler, directory=str(fixtures))
    if args.tls_cert:
        server = ThreadingHTTPServer(("127.0.0.1", 8766), handler)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(args.tls_cert, args.tls_key)
        server.socket = context.wrap_socket(server.socket, server_side=True)
        Thread(target=server.serve_forever, daemon=True).start()
    # A second numeric site keeps the tracker tests independent of public DNS.
    class IPv6LoopbackServer(ThreadingHTTPServer):
        address_family = socket.AF_INET6

    with IPv6LoopbackServer(("::1", 8765), handler) as ipv6:
        Thread(target=ipv6.serve_forever, daemon=True).start()
        with ThreadingHTTPServer(("127.0.0.1", 8765), handler) as server:
            server.serve_forever()


if __name__ == "__main__":
    main()
