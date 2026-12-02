import base64
import gzip
import hashlib
import io
import json
import unittest

from scripts import read_research_evidence as evidence


def make_log(data, *, checksum_data=None):
    raw = json.dumps(data).encode()
    payload = base64.b64encode(gzip.compress(raw)).decode()
    digest = hashlib.sha256(raw if checksum_data is None else checksum_data).hexdigest().upper()
    return raw, f"step DDEVIDENCE1 BEGIN {digest} 1\nstep DDEVIDENCE1 1/1 {payload}\nstep DDEVIDENCE1 END\n"


class ResearchEvidenceTest(unittest.TestCase):
    def setUp(self):
        self.report = {"Schema": 1, "Source": {"Kind": "Steam", "GameSHA256": evidence.GAME_SHA256}, "Methods": [{}]}
        self.raw, self.log = make_log(self.report)

    def test_round_trip(self):
        self.assertEqual(self.raw, evidence.read_payload(io.StringIO(self.log)))

    def test_invalid_framing(self):
        for log in (self.log.replace("1/1", "2/1"), self.log.replace("END", "INVALID"), self.log * 2):
            with self.subTest(log=log):
                with self.assertRaises(ValueError):
                    evidence.read_payload(io.StringIO(log))

    def test_invalid_digest(self):
        _, log = make_log(self.report, checksum_data=b"invalid")
        with self.assertRaisesRegex(ValueError, "SHA256"):
            evidence.read_payload(io.StringIO(log))

    def test_wrong_source(self):
        self.report["Source"]["Kind"] = "Fixture"
        _, log = make_log(self.report)
        with self.assertRaisesRegex(ValueError, "source"):
            evidence.read_payload(io.StringIO(log))


if __name__ == "__main__":
    unittest.main()
