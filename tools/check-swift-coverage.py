# SPDX-License-Identifier: MPL-2.0
"""Gate SightCore total and changed executable line coverage from LLVM LCOV."""

import argparse
from pathlib import Path
import re
import subprocess


SOURCE_ROOT = Path("packages/sight-core/Sources")


def coverage(path):
    """Return {(repo path, line): covered}, excluding generated and test files."""
    hits = {}
    source = None
    for record in path.read_text().splitlines():
        if record.startswith("SF:"):
            file = Path(record[3:]).resolve()
            source = file.relative_to(Path.cwd()) if file.is_relative_to(Path.cwd()) else None
        elif record.startswith("DA:") and source and source.is_relative_to(SOURCE_ROOT):
            number, count, *_ = record[3:].split(",")
            key = (source, int(number))
            hits[key] = hits.get(key, False) or int(count) > 0
        elif record == "end_of_record":
            source = None
    return hits


def changed_lines(base):
    """Yield added-side ranges of Swift lines from an ordinary Git diff."""
    diff = subprocess.check_output(
        ["git", "diff", "--no-ext-diff", "--no-renames", "--unified=0", base, "HEAD", "--", SOURCE_ROOT],
        text=True,
    )
    source = None
    for line in diff.splitlines():
        if line.startswith("+++ "):
            source = Path(line[6:]) if line.startswith("+++ b/") else None
        elif source and (match := re.match(r"@@ .* \+(\d+)(?:,(\d+))? @@", line)):
            start, count = int(match[1]), int(match[2] or 1)
            yield from ((source, number) for number in range(start, start + count))


def passes(label, values, floor, allow_empty=False):
    """Print the measured percentage and return whether it reaches the floor."""
    if not values:
        print(f"{label}: no executable lines")
        return allow_empty
    covered = sum(values)
    percent = covered / len(values) * 100
    print(f"{label}: {covered}/{len(values)} = {percent:.2f}% (minimum {floor}%)")
    return covered * 100 >= floor * len(values)


def main():
    """Read the coverage file and compare the commit against its Git base."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lcov", type=Path)
    parser.add_argument("base")
    args = parser.parse_args()
    hits = coverage(args.lcov)
    new = [hits[line] for line in changed_lines(args.base) if line in hits]
    total_ok = passes("SightCore", list(hits.values()), 85)
    changed_ok = passes("Changed SightCore lines", new, 90, allow_empty=True)
    raise SystemExit(0 if total_ok and changed_ok else 1)


if __name__ == "__main__":
    main()
