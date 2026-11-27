# SPDX-License-Identifier: MPL-2.0
"""Serve deterministic loopback pages and an optional untrusted TLS fixture."""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import ssl
from threading import Thread


class Handler(SimpleHTTPRequestHandler):
    """Handle explicitly scoped redirects before falling back to static fixtures."""

    def do_GET(self):
        """Serve a fixture or redirect to the second fixture."""
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/second.html")
            self.send_header("Content-Length", "0")
            self.end_headers()
        else:
            super().do_GET()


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
