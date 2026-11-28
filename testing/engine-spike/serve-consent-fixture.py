#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Serve three synthetic sites and pack two CRX3 versions with the same disposable key."""

import argparse
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import secrets
import shutil
import subprocess
import tempfile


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
    chrome = parser.parse_args().chrome.resolve(strict=True)
    source = Path(__file__).with_name("consent-fixture")
    route = "/sight-consent-" + secrets.token_hex(8)
    with tempfile.TemporaryDirectory(prefix="sight-consent-") as temp, ThreadingHTTPServer(
        ("127.0.0.1", 0), partial(Fixture, route=route)
    ) as server:
        root = Path(temp)
        urls = [f"http://{host}:{server.server_port}{route}"
                for host in ("127.0.0.1", "localhost", "sub.localhost")]
        for version in ("1", "2"):
            directory = root / f"v{version}"
            shutil.copytree(source, directory)
            manifest = directory / "manifest.json"
            data = json.loads(manifest.read_text())
            data["version"] = version
            manifest.write_text(json.dumps(data))
            (directory / "sites.js").write_text("const fixtureURLs = " + json.dumps(urls) + ";\n")
            command = [str(chrome), "--use-mock-keychain", f"--user-data-dir={root / 'packer'}", f"--pack-extension={directory}"]
            if version == "2":
                command.append(f"--pack-extension-key={root / 'v1.pem'}")
            subprocess.run(command, check=True)
            print((root / f"v{version}.crx").resolve(strict=True), flush=True)
        print(*urls, sep="\n", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
