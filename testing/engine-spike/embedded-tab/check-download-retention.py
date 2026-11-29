# SPDX-License-Identifier: MPL-2.0
"""Exercise the offline release check with synthetic stores on macOS or Linux."""

from contextlib import closing
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import plyvel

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

    def test_only_matching_security_metadata_blocks_release(self):
        metadata = self.profile / 'DownloadMetadata'
        metadata.write_bytes(self.marker)
        with self.assertRaisesRegex(AssertionError, 'records remain'):
            self.inspect().require_session_only('Metadata')
        metadata.write_bytes(b'unrelated URL')
        self.inspect().require_session_only('Unrelated')

    def test_compressed_live_value_blocks_release_without_raw_matches(self):
        self.fixture.regular_marker = 'canary' * 128
        marker = (self.base + '/attachment/' + self.fixture.regular_marker + '/').encode()
        proto = self.profile / 'shared_proto_db'
        with plyvel.DB(str(proto), create_if_missing=True):
            pass
        with plyvel.DB(str(proto / 'metadata'), create_if_missing=True, compression='snappy') as db:
            db.put(b'key', marker)
            db.compact_range()
        result = self.inspect()
        self.assertEqual(result.proto_file_matches, 0)
        self.assertEqual(result.proto_record_matches, 1)
        with self.assertRaisesRegex(AssertionError, 'live shared proto'):
            result.require_session_only('Compressed entry')

    def test_deleted_key_passes_without_mutating_the_original_store(self):
        proto = self.profile / 'shared_proto_db'
        with plyvel.DB(str(proto), create_if_missing=True) as db:
            db.put(self.marker, b'transfer')
            db.delete(self.marker)

        def snapshot():
            return {path.name: path.read_bytes() for path in proto.iterdir()}

        before = snapshot()
        result = self.inspect()
        self.assertGreater(result.proto_file_matches, 0)
        self.assertEqual(result.proto_record_matches, 0)
        result.require_session_only('Deleted key')
        self.assertEqual(before, snapshot())

    def test_compressed_private_marker_blocks_observation(self):
        self.fixture.private_marker = 'sensitive' * 128
        proto = self.profile / 'shared_proto_db'
        with plyvel.DB(str(proto), create_if_missing=True, compression='snappy') as db:
            db.put(b'transfer', self.fixture.private_marker.encode())
            db.compact_range()
        with self.assertRaisesRegex(AssertionError, 'Private marker found in live'):
            self.inspect()

    def test_unavailable_or_unreadable_store_never_passes_release(self):
        proto = self.profile / 'shared_proto_db'
        proto.mkdir()
        (proto / '000003.log').write_bytes(b'unrelated')
        with patch.dict('sys.modules', {'plyvel': None}):
            with self.assertRaisesRegex(AssertionError, 'logical verification'):
                self.inspect().require_session_only('Unknown')
        with self.assertRaisesRegex(AssertionError, 'Cannot verify'):
            self.inspect()

    def test_damaged_table_never_reports_zero_live_matches(self):
        proto = self.profile / 'shared_proto_db'
        with plyvel.DB(str(proto), create_if_missing=True) as db:
            db.put(b'transfer', self.marker)
            db.compact_range()
        table, = proto.glob('*.ldb')
        with table.open('r+b') as f:
            first = f.read(1)
            f.seek(0)
            f.write(bytes([first[0] ^ 1]))
        with self.assertRaisesRegex(AssertionError, 'Cannot verify'):
            self.inspect()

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
