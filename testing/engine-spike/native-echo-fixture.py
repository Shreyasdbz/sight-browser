#!/usr/bin/python3
# SPDX-License-Identifier: MPL-2.0
"""Answer a single fixed test message. Only the fixture launch count is persisted."""

import json
from pathlib import Path
import struct
import sys

with Path(__file__).with_name("launches").open("ab") as launches:
    launches.write(b"1")

size = struct.unpack("=I", sys.stdin.buffer.read(4))[0]
if size <= 128 and json.loads(sys.stdin.buffer.read(size)) == {"fixture": "ping"}:
    reply = b'{"fixture":"pong"}'
    sys.stdout.buffer.write(struct.pack("=I", len(reply)) + reply)
    sys.stdout.buffer.flush()
