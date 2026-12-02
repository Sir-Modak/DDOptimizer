"""Extract and verify a single DDOptimizer research payload from an Actions log."""

import argparse
import base64
import gzip
import hashlib
import io
import json
from pathlib import Path
import re
import sys


LIMIT = 768 * 1024
MAX_CHUNKS = 520
GAME_SHA256 = "A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A"
START = re.compile(r"DDEVIDENCE1 BEGIN ([A-F0-9]{64}) ([1-9][0-9]{0,2})$")
CHUNK = re.compile(r"DDEVIDENCE1 ([1-9][0-9]{0,2})/([1-9][0-9]{0,2}) ([A-Za-z0-9+/=]{1,2048})$")


def read_payload(lines):
    expected_hash = None
    chunks = []
    closed = False
    for line in lines:
        line = line.rstrip()
        if match := START.search(line):
            if expected_hash is not None:
                raise ValueError("Multiple evidence payloads")
            expected_hash, count = match[1], int(match[2])
            if count > MAX_CHUNKS:
                raise ValueError("Too many evidence chunks")
        elif match := CHUNK.search(line):
            if expected_hash is None or closed or int(match[1]) != len(chunks) + 1 or int(match[2]) != count:
                raise ValueError("Unordered or unexpected evidence chunk")
            chunks.append(match[3])
        elif line.endswith("DDEVIDENCE1 END"):
            if expected_hash is None or closed or len(chunks) != count:
                raise ValueError("Incomplete or unexpected evidence ending")
            closed = True
    if not closed:
        raise ValueError("No complete evidence payload")

    compressed = base64.b64decode("".join(chunks), validate=True)
    with gzip.GzipFile(fileobj=io.BytesIO(compressed)) as stream:
        raw = stream.read(LIMIT + 1)
    if len(raw) > LIMIT or hashlib.sha256(raw).hexdigest().upper() != expected_hash:
        raise ValueError("Research payload size or SHA256 mismatch")
    report = json.loads(raw)
    if (report.get("Schema") != 1 or
            report.get("Source", {}).get("Kind") != "Steam" or
            report["Source"].get("GameSHA256") != GAME_SHA256 or
            not report.get("Methods")):
        raise ValueError("Unexpected report schema, source or empty analysis")
    return raw


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    target = parser.parse_args().output
    raw = read_payload(sys.stdin)
    with target.open("xb") as stream:
        stream.write(raw)


if __name__ == "__main__":
    main()
