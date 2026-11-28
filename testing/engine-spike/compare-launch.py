# SPDX-License-Identifier: MPL-2.0
"""Compare one-page launch samples on an Apple silicon Mac. See docs/research/chromium.md."""
import argparse
import json
import os
import plistlib
import subprocess
import tempfile
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from queue import Queue

WEBKIT_HELPERS = ("com.apple.WebKit.WebContent", "com.apple.WebKit.Networking", "com.apple.WebKit.GPU")


def processes():
    rows = subprocess.check_output(["ps", "-axo", "pid=,ppid=,rss=,comm="], text=True)
    result = {}
    for row in rows.splitlines():
        pid, parent, rss, executable = row.split(maxsplit=3)
        result[int(pid)] = (int(parent), int(rss), Path(executable).name)
    return result


def resident_sample(engine, pid, before):
    current = processes()
    selected = {pid}
    if engine == "WebKit":
        # WebKit launches XPC services outside the app's direct process tree.
        selected.update(child for child, (_, _, name) in current.items()
                        if child not in before and name.startswith(WEBKIT_HELPERS))
    else:
        while True:
            children = {child for child, (parent, _, _) in current.items() if parent in selected}
            if children.issubset(selected):
                break
            selected.update(children)
    return {"mib_rss": round(sum(current[child][1] for child in selected) / 1024, 1),
            "processes": len(selected)}


class Fixture(BaseHTTPRequestHandler):
    def handle(self):
        # The benchmark stops the isolated app after its beacon. An outstanding
        # favicon or other incidental request can disconnect during that shutdown.
        try:
            super().handle()
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        if self.path.startswith("/ready/"):
            self.server.beacons.put((self.path, time.monotonic()))
            self.send_response(204)
            self.end_headers()
        elif self.path.startswith("/fixture/"):
            token = self.path.removeprefix("/fixture/")
            if len(token) != 32 or any(char not in "0123456789abcdef" for char in token):
                self.send_error(404)
                return
            body = ('<!doctype html><title>Sight fixture</title><h1>Fixture</h1>'
                    '<script>requestAnimationFrame(()=>requestAnimationFrame(()=>'
                    f'fetch("/ready/{token}")))</script>').encode()
            self.send_response(200)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_error(404)

    def log_message(self, *args):
        pass


def run_once(engine, executable, server, measure_memory):
    with tempfile.TemporaryDirectory(prefix="sight-engine-") as directory:
        token = uuid.uuid4().hex
        url = f"http://127.0.0.1:{server.server_port}/fixture/{token}"
        command = [str(executable)]
        env = os.environ.copy()
        if engine == "WebKit":
            tab = str(uuid.uuid4())
            session = {"tabs": [{"id": tab, "url": url}], "selectedID": tab, "closed": []}
            (Path(directory) / "session.json").write_text(json.dumps({"version": 1, "session": session}))
            env["SIGHT_TEST_SESSION_PATH"] = directory
        else:
            command.extend(["--use-mock-keychain", "--cache-path=" + directory, "--user-data-dir=" + directory, "--url=" + url])
        before = processes()
        start = time.monotonic()
        process = subprocess.Popen(command, cwd=directory, env=env, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL)
        try:
            tag, stamp = server.beacons.get(timeout=20)
            if tag != "/ready/" + token:
                raise RuntimeError("Received a beacon from a different run")
            result = {"engine": engine, "launch_ms": round(1000 * (stamp - start))}
            if measure_memory:
                time.sleep(30)
                result.update(resident_sample(engine, process.pid, before))
            print(json.dumps(result), flush=True)
        finally:
            process.terminate()
            try:
                process.wait(timeout=8)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sight_app", type=Path)
    parser.add_argument("cefclient_app", type=Path)
    args = parser.parse_args()
    sight = args.sight_app.resolve() / "Contents"
    with (sight / "Info.plist").open("rb") as plist:
        if plistlib.load(plist)["CFBundleIdentifier"] != "org.sightbrowser.EngineStudy":
            parser.error("Build a disposable Sight Debug bundle using the research guide")
    engines = {"WebKit": sight / "MacOS/Sight", "CEF": args.cefclient_app.resolve() / "Contents/MacOS/cefclient"}
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.beacons = Queue()
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            for pair in range(5):
                for engine in (["CEF", "WebKit"] if pair % 2 == 0 else ["WebKit", "CEF"]):
                    run_once(engine, engines[engine], server, measure_memory=pair == 0)
                    time.sleep(1)
        finally:
            server.shutdown()


if __name__ == "__main__":
    main()
