#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Exercise the native directory lease across macOS processes with synthetic files."""
from pathlib import Path
import select
import stat
import subprocess
import tempfile
import unittest
import uuid


class DownloadScratchTest(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix='sight-download-lease-test-')
        self.addCleanup(workspace.cleanup)
        root = Path(workspace.name).resolve()
        self.temp = root / 'temporary'
        self.temp.mkdir(mode=0o700)
        self.parent = self.temp / 'org.sightbrowser.chromium-downloads'
        self.helper = root / 'lease'
        here = Path(__file__).resolve().parent
        native = here.parents[2] / 'apps/macos/Chromium'
        subprocess.run(['xcrun', 'clang++', '-std=c++20', '-fobjc-arc', '-framework', 'Foundation',
                        '-I', native, native / 'ChromiumDownloadScratch.mm', here / 'download-scratch.mm',
                        '-o', self.helper], check=True)

    def launch(self):
        process = subprocess.Popen([self.helper, self.temp], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, text=True)

        def cleanup():
            if process.poll() is None:
                process.kill()
            process.communicate(timeout=5)

        self.addCleanup(cleanup)
        return process

    def directory(self, process):
        self.assertTrue(select.select([process.stdout], [], [], 5)[0], 'Timed out acquiring lease')
        directory = Path(process.stdout.readline().rstrip())
        self.assertEqual(directory.parent, self.parent)
        self.assertEqual(stat.S_IMODE(directory.stat().st_mode), 0o700)
        return directory

    def stop(self, process, directory):
        process.communicate('q', timeout=5)
        self.assertEqual(process.returncode, 0)
        self.assertFalse(directory.exists())

    def test_reclaim_only_dead_process_directories(self):
        crashed = self.launch()
        stale = self.directory(crashed)
        partial = stale / 'Unconfirmed fixture.crdownload'
        partial.write_bytes(b'partial')
        outside = self.temp / 'outside'
        outside.mkdir()
        sentinel = outside / 'keep.txt'
        sentinel.touch()
        (stale / 'link').symlink_to(outside, target_is_directory=True)
        sibling = self.parent / str(uuid.uuid4()).upper()
        sibling.symlink_to(outside, target_is_directory=True)
        unrelated = self.parent / 'unrelated'
        unrelated.mkdir(mode=0o700)

        peers = [self.launch() for _ in range(8)]
        leases = [self.directory(peer) for peer in peers]
        self.assertEqual(len(set(leases)), len(peers))
        for lease in leases:
            (lease / 'payload').touch()
        crashed.kill()
        crashed.wait(timeout=5)
        self.assertTrue(partial.exists())
        recovering = self.launch()
        recovered = self.directory(recovering)
        self.assertFalse(stale.exists())
        self.stop(recovering, recovered)
        for peer, lease in zip(peers, leases):
            self.assertTrue((lease / 'payload').is_file())
            self.stop(peer, lease)
        self.assertTrue(sibling.is_symlink())
        self.assertTrue(sentinel.exists())
        self.assertTrue(unrelated.is_dir())


if __name__ == '__main__':
    unittest.main()
