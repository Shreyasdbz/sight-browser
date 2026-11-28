#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Serve synthetic loopback sites and pack two CRX3 versions with the same disposable key."""

import argparse
import base64
from contextlib import ExitStack
from functools import partial
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import secrets
import shutil
import ssl
import subprocess
import tempfile
from threading import Thread


class Fixture(BaseHTTPRequestHandler):
    def __init__(self, *args, route, **kwargs):
        self.route = route
        super().__init__(*args, **kwargs)

    def do_GET(self):
        if self.path != self.route:
            self.send_error(404)
            return
        body = b"""<!doctype html><title>Sight consent fixture</title><h1>Site consent</h1>
<pre></pre><script>
function show() {
  const data = document.documentElement.dataset;
  document.querySelector('pre').textContent = location.host + '\\nContent script: ' +
    (data.sightFixture || 'absent') + '\\nInstall-time script: ' + (data.installProbe || 'absent');
}
new MutationObserver(show).observe(document.documentElement, { attributes: true });
show();
</script>"""
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("chrome", type=Path, help="Chrome executable used only to pack the fixtures")
    parser.add_argument("--tls-cert", type=Path, help="Add a same-host HTTPS control using this fixture certificate")
    parser.add_argument("--tls-key", type=Path)
    args = parser.parse_args()
    if bool(args.tls_cert) != bool(args.tls_key):
        parser.error("--tls-cert and --tls-key must be supplied together")
    chrome = args.chrome.resolve(strict=True)
    source = Path(__file__).with_name("consent-fixture")
    route = "/sight-consent-" + secrets.token_hex(8)
    handler = partial(Fixture, route=route)
    with ExitStack() as stack:
        root = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="sight-consent-")))
        server = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), handler))
        urls = [f"http://{host}:{server.server_port}{route}"
                for host in ("127.0.0.1", "localhost", "sub.localhost")]
        if args.tls_cert:
            tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            tls.load_cert_chain(args.tls_cert, args.tls_key)
            secure = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), handler))
            secure.socket = tls.wrap_socket(secure.socket, server_side=True)
            Thread(target=secure.serve_forever, daemon=True).start()
            stack.callback(secure.shutdown)
            urls.append(f"https://localhost:{secure.server_port}{route}")
        for version in ("1", "2"):
            directory = root / f"v{version}"
            shutil.copytree(source, directory)
            manifest = directory / "manifest.json"
            data = json.loads(manifest.read_text())
            data["version"] = version
            if args.tls_cert:
                data["host_permissions"].append("https://*/*")
                data["content_scripts"][0]["matches"].append("https://localhost/*")
            manifest.write_text(json.dumps(data))
            (directory / "sites.js").write_text("const fixtureURLs = " + json.dumps(urls) + ";\n")
            command = [str(chrome), "--use-mock-keychain", f"--user-data-dir={root / 'packer'}", f"--pack-extension={directory}"]
            if version == "2":
                command.append(f"--pack-extension-key={root / 'v1.pem'}")
            subprocess.run(command, check=True)
            print((root / f"v{version}.crx").resolve(strict=True), flush=True)
        print(*urls, sep="\n", flush=True)
        if args.tls_cert:
            signing_key = subprocess.check_output([
                "openssl", "pkey", "-in", str(root / "v1.pem"), "-pubout", "-outform", "der"])
            digest = hashlib.sha256(signing_key).hexdigest()[:32]
            extension_id = "".join(chr(ord("a") + int(digit, 16)) for digit in digest)
            public_key = subprocess.check_output([
                "openssl", "x509", "-in", str(args.tls_cert), "-pubkey", "-noout"])
            spki = subprocess.check_output(
                ["openssl", "pkey", "-pubin", "-outform", "der"], input=public_key)
            metadata = root / "study.json"
            metadata.write_text(json.dumps({"urls": urls, "id": extension_id,
                "tlsPin": base64.b64encode(hashlib.sha256(spki).digest()).decode("ascii")}))
            print(metadata, flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
