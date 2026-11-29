# SPDX-License-Identifier: MPL-2.0
"""Exercise the offline release check with synthetic stores on macOS or Linux."""

from contextlib import closing
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest

from download_retention import inspect_retention


class DownloadRetentionTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.profile = self.root / 'Sight Default'
        self.profile.mkdir()
        self.base = 'http://127.0.0.1:1234'
        self.fixture = SimpleNamespace(regular_marker='regular-marker', private_marker='private-marker',
                                       cookies={'private': 'private-cookie'})
        self.marker = (self.base + '/attachment/regular-marker/approved').encode()
        self.history = self.profile / 'History'
        with closing(sqlite3.connect(self.history)) as db:
            db.executescript('''
                CREATE TABLE downloads(id INTEGER);
                CREATE TABLE downloads_url_chains(id INTEGER);
                CREATE TABLE downloads_slices(id INTEGER);
                CREATE TABLE urls(id INTEGER, url TEXT);
                CREATE TABLE visits(url INTEGER);
                INSERT INTO visits VALUES (1);
            ''')
            db.execute('INSERT INTO urls VALUES (1, ?)', (self.base + '/page/regular',))
            db.commit()

    def inspect(self, after_crash=False):
        return inspect_retention(self.root, self.base, self.fixture, 'Synthetic profile', after_crash)

    def test_each_sql_store_independently_blocks_release(self):
        self.inspect().require_session_only('Clean')
        for table in ('downloads', 'downloads_url_chains', 'downloads_slices'):
            with self.subTest(table=table), closing(sqlite3.connect(self.history)) as db:
                db.execute('INSERT INTO ' + table + ' VALUES (1)')
                db.commit()
                original = self.history.read_bytes()
                with self.assertRaisesRegex(AssertionError, 'records remain'):
                    self.inspect(after_crash=True).require_session_only('Recovery')
                self.assertEqual(original, self.history.read_bytes())
                db.execute('DELETE FROM ' + table)
                db.commit()

    def test_security_metadata_and_shared_database_have_distinct_outcomes(self):
        metadata = self.profile / 'DownloadMetadata'
        metadata.write_bytes(self.marker)
        with self.assertRaisesRegex(AssertionError, 'records remain'):
            self.inspect().require_session_only('Metadata')
        metadata.write_bytes(b'unrelated URL')
        self.inspect().require_session_only('Unrelated')
        proto = self.profile / 'shared_proto_db'
        proto.mkdir()
        (proto / '000003.log').write_bytes(self.marker)
        with self.assertRaisesRegex(AssertionError, 'logical verification'):
            self.inspect().require_session_only('Shared store')

    def test_missing_control_or_private_marker_fails_observation(self):
        journal = self.root / 'fixture-journal'
        journal.write_bytes(self.fixture.cookies['private'].encode('utf-16-le'))
        with self.assertRaisesRegex(AssertionError, 'Private marker'):
            self.inspect()
        journal.unlink()
        with closing(sqlite3.connect(self.history)) as db:
            db.execute('DELETE FROM visits')
            db.commit()
        with self.assertRaisesRegex(AssertionError, 'navigation history'):
            self.inspect()


if __name__ == '__main__':
    unittest.main()
