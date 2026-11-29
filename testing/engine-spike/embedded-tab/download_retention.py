# SPDX-License-Identifier: MPL-2.0
"""Inspect a stopped, disposable Chromium download fixture without modifying its databases."""

from contextlib import closing
from dataclasses import dataclass
import mmap
from pathlib import Path
import shutil
import sqlite3
import tempfile
from typing import Optional


def contains_marker(path, needles):
    if path.is_symlink() or not path.is_file() or not path.stat().st_size:
        return False
    with path.open('rb') as file, mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as content:
        return any(content.find(needle) >= 0 for needle in needles)


def count_store_matches(plyvel, store, transfer_url, private_needles):
    # Opening LevelDB may replay its journal, even when we only want to read.
    with tempfile.TemporaryDirectory() as temp:
        for path in store.iterdir():
            if path.is_symlink():
                raise AssertionError('Unexpected symlink in shared proto store')
            if path.is_file():
                shutil.copyfile(path, Path(temp) / path.name)
        matches = 0
        try:
            with plyvel.DB(temp, create_if_missing=False, paranoid_checks=True) as db:
                # The raw cursor checks status even when the final block is unreadable.
                with db.raw_iterator(verify_checksums=True, fill_cache=False) as entries:
                    entries.seek_to_first()
                    while entries.valid():
                        key, value = entries.item()
                        if any(marker in key or marker in value for marker in private_needles):
                            raise AssertionError('Private marker found in live shared proto record')
                        if transfer_url in key or transfer_url in value:
                            matches += 1
                        entries.next()
        except plyvel.Error:
            raise AssertionError('Cannot verify shared proto store on fixture copy') from None
        return matches


def live_proto_matches(profile, transfer_url, private_needles):
    """Count current matching records on disposable copies. None means the reader is unavailable."""
    roots = list(profile.rglob('shared_proto_db'))
    if not roots:
        return 0
    try:
        import plyvel
    except ImportError:
        return None
    matches = 0
    for root in roots:
        if root.is_symlink() or not root.is_dir():
            raise AssertionError('Invalid shared proto store')
        matches += count_store_matches(plyvel, root, transfer_url, private_needles)
        # Chromium also keeps a separate LevelDB under shared_proto_db/metadata.
        for store in root.rglob('*'):
            if store.is_dir():
                matches += count_store_matches(plyvel, store, transfer_url, private_needles)
    return matches


@dataclass
class DownloadRetention:
    downloads: int = 0
    chain_urls: int = 0
    slices: int = 0
    metadata_matches: int = 0
    proto_file_matches: int = 0
    proto_record_matches: Optional[int] = None

    def require_session_only(self, stage):
        if self.downloads or self.chain_urls or self.slices or self.metadata_matches:
            raise AssertionError(f'{stage}: regular download records remain')
        if self.proto_record_matches is None:
            raise AssertionError(f'{stage}: install the QA LevelDB reader (plyvel) for logical verification')
        if self.proto_record_matches:
            raise AssertionError(f'{stage}: live shared proto download records remain')


def inspect_retention(profile, base, fixture, stage, after_crash=False):
    regular = profile / 'Sight Default' / 'History'
    if not regular.is_file():
        raise AssertionError('Missing regular fixture history database')
    result = DownloadRetention()
    for history in profile.rglob('History'):
        with tempfile.TemporaryDirectory() as temp:
            if after_crash:
                # SQLite may need to recover a hot journal. Let it recover a fixture copy.
                copy = Path(temp) / 'History'
                for suffix in ('', '-wal', '-journal'):
                    part = history.with_name('History' + suffix)
                    if part.exists():
                        shutil.copyfile(part, copy.with_name('History' + suffix))
                uri = copy.as_uri() + '?mode=rw'
            else:
                uri = history.as_uri() + '?mode=ro'
            with closing(sqlite3.connect(uri, uri=True)) as db:
                result.downloads += db.execute('SELECT COUNT(*) FROM downloads').fetchone()[0]
                result.chain_urls += db.execute('SELECT COUNT(*) FROM downloads_url_chains').fetchone()[0]
                result.slices += db.execute('SELECT COUNT(*) FROM downloads_slices').fetchone()[0]
                if history == regular:
                    visited = db.execute('SELECT 1 FROM visits JOIN urls ON urls.id = visits.url WHERE urls.url = ?',
                                         (base + '/page/regular',)).fetchone()
                    if not visited:
                        raise AssertionError('Unrelated regular navigation history was lost')
    needles = [marker.encode(encoding) for marker in (fixture.private_marker, fixture.cookies['private'])
               for encoding in ('utf-8', 'utf-16-le')]
    transfer_url = (base + '/attachment/' + fixture.regular_marker + '/').encode()
    for path in profile.rglob('*'):
        if contains_marker(path, needles):
            raise AssertionError('Private marker found in persisted profile')
        if path.name == 'DownloadMetadata':
            result.metadata_matches += contains_marker(path, [transfer_url])
        elif 'shared_proto_db' in path.relative_to(profile).parts:
            result.proto_file_matches += contains_marker(path, [transfer_url])
    result.proto_record_matches = live_proto_matches(profile, transfer_url, needles)
    live_count = 'unchecked' if result.proto_record_matches is None else str(result.proto_record_matches)
    print(f'{stage}: {result.downloads} download rows, {result.chain_urls} chain URLs, {result.slices} slices, '
          f'{result.metadata_matches} matching DownloadMetadata files; '
          f'{live_count} matching live shared proto records, '
          f'{result.proto_file_matches} shared proto files contain fixture URL bytes', flush=True)
    return result
