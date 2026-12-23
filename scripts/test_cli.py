"""Run against the executable passed by zig build test or an installed Truffe."""

import csv
import json
import math
import os
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

BINARY = Path(sys.argv.pop(1)).resolve()
FIXTURES = Path(__file__).resolve().parents[1] / "fixtures/independent"


class TruffeCli(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)

    def cli(self, *args, code=0):
        result = subprocess.run(
            [BINARY, *map(str, args)], cwd=self.work, text=True, capture_output=True
        )
        self.assertEqual(result.returncode, code, (args, result.stderr))
        if code:
            self.assertEqual(result.stdout, "")
            return result.stderr
        self.assertEqual(result.stderr, "")
        return result.stdout

    def report(self, *args):
        return json.loads(self.cli(*args))

    def rows(self, *args):
        return list(csv.DictReader(self.cli(*args, "--format", "csv").splitlines()))

    def compare(self, truth, detection, matches=0, misses=0, false_alarms=0, ambiguous=0):
        path = self.work / "detection.json"
        path.write_text(json.dumps(detection))
        self.assertEqual(
            self.report("compare", truth, path),
            dict(schema_version=1, matches=matches, misses=misses,
                 false_alarms=false_alarms, ambiguous=ambiguous),
        )

    def test_independent_signals_and_generator(self):
        for identity, start, count, gain in [
            (0, 36, 548, -0.75j),
            (1, 4096, 8192, 0.5 + 0.25j),
            (2, 719, 1536, -0.375 + 0.625j),
        ]:
            with self.subTest(identity=identity):
                fixture = FIXTURES / f"nid2_{identity}_idx{start}"
                capture = fixture / "capture.json"
                inspection = self.report("inspect", capture)
                self.assertEqual(inspection["sample_count"], count)
                self.assertGreater(inspection["energy"], 0)

                report = self.report("detect", capture)
                peak, = report["candidates"]
                self.assertEqual(peak["n_id_2"], identity)
                self.assertEqual(peak["sample_index"], start)
                self.assertEqual(peak["status"], "pss_only")
                self.assertAlmostEqual(peak["score"], 1.0, delta=1e-12)
                self.assertNotEqual(peak["competing_nid2"], identity)
                self.assertAlmostEqual(peak["competing_nid2_score"], 1 / 127**2, delta=1e-9)
                self.compare(fixture / "truth.json", report, matches=1)

                output = self.work / f"generated_{identity}"
                generated = self.report(
                    "generate", output, "--n-id-2", identity, "--samples", count,
                    "--start", start, "--gain-re", gain.real, "--gain-im", gain.imag,
                )
                self.assertEqual(generated, json.loads(capture.read_text()))
                expected = (fixture / "samples.cf32").read_bytes()
                actual = (output / generated["iq_file"]).read_bytes()
                self.assertEqual(len(actual), len(expected))
                for (a,), (b,) in zip(struct.iter_unpack("<f", actual), struct.iter_unpack("<f", expected)):
                    self.assertAlmostEqual(a, b, delta=1e-9)
                (output / "truth.json").unlink()
                self.assertEqual(self.report("detect", output / "capture.json")["candidates"][0]["sample_index"], start)

    def test_negative_signals(self):
        for label, args in [
            ("silence", ["--kind", "silence"]),
            ("impulse", ["--kind", "impulse", "--start", 512]),
            ("active", ["--kind", "tone", "--tone-bin", -64]),
            ("dc", ["--kind", "tone", "--tone-bin", 0]),
            ("outside", ["--kind", "tone", "--tone-bin", 185]),
        ]:
            with self.subTest(label=label):
                self.report("generate", label, "--samples", 1024, *args)
                capture = Path(label) / "capture.json"
                energy = self.report("inspect", capture)["energy"]
                self.assertAlmostEqual(energy, {"silence": 0, "impulse": 1}.get(label, 1024), delta=1e-4)
                raw = (self.work / label / "samples.cf32").read_bytes()
                if label == "impulse":
                    self.assertEqual(struct.unpack_from("<ff", raw, 512 * 8), (1, 0))
                if label in ("active", "dc", "outside"):
                    i, q = struct.unpack_from("<ff", raw, 8)
                    phase = {"active": -math.pi / 4, "dc": 0, "outside": 185 * math.pi / 256}[label]
                    self.assertAlmostEqual(math.atan2(q, i), phase)
                report = self.report("detect", capture)
                self.assertEqual(report["candidates"], [])
                self.compare(Path(label) / "truth.json", report)

    def test_invalid_inputs(self):
        capture = self.work / "capture.json"
        iq = self.work / "samples.cf32"
        metadata = json.loads((FIXTURES / "nid2_0_idx36/capture.json").read_text())
        data = bytes(metadata["sample_count"] * 8)
        for override, raw, error in [
            ({"schema_version": 2}, data, "UnsupportedSchema"),
            ({"profile": "other"}, data, "UnsupportedProfile"),
            ({"sample_format": "ci32_le"}, data, "UnsupportedSampleFormat"),
            ({"sample_rate_hz": 15360000}, data, "UnsupportedSampleRate"),
            ({"iq_file": "../samples.cf32"}, data, "InvalidIqFile"),
            ({"iq_file": str(iq)}, data, "InvalidIqFile"),
            ({"sample_count": 1}, data, "SampleCountMismatch"),
            ({}, data[:-8], "SampleCountMismatch"),
            ({}, data[:-1], "TruncatedSamplePair"),
            ({}, data[:-4] + struct.pack("<f", math.nan), "NonFiniteSample"),
            ({}, struct.pack("<f", math.inf) + data[4:], "NonFiniteSample"),
            ({"expected": None}, data, "UnknownField"),
        ]:
            with self.subTest(override=override, error=error):
                capture.write_text(json.dumps({**metadata, **override}))
                iq.write_bytes(raw)
                for command in ["inspect", "detect"]:
                    self.assertIn(error, self.cli(command, capture, code=1))

        capture.write_text(json.dumps(metadata))
        with iq.open("wb") as file:
            file.truncate(16 * 1024 * 1024 + 8)
        self.assertIn("CaptureTooLarge", self.cli("detect", capture, code=1))

        iq.unlink()
        os.mkfifo(iq)
        for command in ["inspect", "detect"]:
            result = subprocess.run(
                [BINARY, command, str(capture)],
                cwd=self.work,
                text=True,
                capture_output=True,
                timeout=5,
            )
            self.assertEqual(result.returncode, 1)
            self.assertIn("NotRegularFile", result.stderr)

        iq.unlink()
        iq.write_bytes(data)
        base = json.dumps(metadata)
        capture.write_text(base + " " * (65536 - len(base)))
        self.assertEqual(self.report("inspect", capture)["sample_count"], metadata["sample_count"])
        capture.write_text(base + " " * (65537 - len(base)))
        self.assertIn("StreamTooLong", self.cli("inspect", capture, code=1))

    def test_compare_counts_misses_false_alarms_and_ambiguity(self):
        directory = FIXTURES / "nid2_2_idx719"
        truth = directory / "truth.json"
        report = self.report("detect", directory / "capture.json")
        peak = report["candidates"][0]
        peak["sample_index"] += 1
        self.compare(truth, report, misses=1, false_alarms=1)
        peak.update(status="ambiguous", competing_nid2_score=0.46, score=0.5)
        self.compare(truth, report, misses=1, ambiguous=1)
        self.assertIn("SampleCountMismatch", self.cli(
            "compare", FIXTURES / "nid2_1_idx4096/truth.json", "detection.json", code=1
        ))

    def test_csv_and_usage(self):
        self.assertIn("generate", self.cli("--help"))
        self.assertIn("generate", self.cli("generate", "--help"))
        self.assertIn("generate", self.cli("generate", "-h", "--format", "csv"))
        self.assertFalse((self.work / "--help").exists())
        self.assertFalse((self.work / "-h").exists())
        self.cli("generate", "-x", code=2)
        self.assertFalse((self.work / "-x").exists())
        self.assertIn("truffe", self.cli("--version"))
        self.cli("unknown", code=2)
        self.cli("generate", "bad", "--n-id-2", 3, code=1)
        self.cli("detect", code=2)
        self.cli("inspect", "invalid", "--format", "xml", code=2)
        self.assertEqual(self.rows("generate", "data")[0]["iq_file"], "samples.cf32")
        capture = "data/capture.json"
        self.assertEqual(self.rows("inspect", capture)[0]["sample_count"], "8192")
        self.assertEqual(self.rows("detect", capture)[0]["sample_index"], "4096")
        (self.work / "detection.json").write_text(self.cli("detect", capture))
        self.assertEqual(self.rows("compare", "data/truth.json", "detection.json")[0]["matches"], "1")


if __name__ == "__main__":
    unittest.main()
