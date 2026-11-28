# SPDX-License-Identifier: MPL-2.0
"""Serve deterministic loopback pages and an optional untrusted TLS fixture."""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import ssl
from threading import Lock, Thread
from time import sleep


class Handler(SimpleHTTPRequestHandler):
    """Handle explicitly scoped redirects before falling back to static fixtures."""

    address_requests = set()
    history_requests = set()
    history_lock = Lock()

    def do_GET(self):
        """Serve a fixture or redirect to the second fixture."""
        if self.path == "/redirect":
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
    with ThreadingHTTPServer(("127.0.0.1", 8765), handler) as server:
        server.serve_forever()


if __name__ == "__main__":
    main()
