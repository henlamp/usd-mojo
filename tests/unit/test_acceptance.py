"""A previous successful report cannot satisfy a new acceptance run."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import acceptance


class AcceptanceReports(unittest.TestCase):
    def test_missing_fresh_report_preserves_old_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            build = Path(directory)
            old = {"status": "passed", "source_sha256": "same-source"}
            (build / "verification.json").write_text(json.dumps(old))
            (build / "package-verification.json").write_text(json.dumps(old))
            (build / "sdk.log").write_text("previous SDK log")
            (build / "acceptance.json").write_text(json.dumps({"completed": True}))
            with (
                patch.object(acceptance, "BUILD", build),
                patch.object(acceptance, "source_hash", return_value="same-source"),
                patch.object(sys, "argv", ["acceptance", "--execution-kind", "native"]),
                patch.object(subprocess, "check_output", return_value="Mojo 1.2.0"),
                patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0)),
                self.assertRaises(FileNotFoundError),
            ):
                acceptance.main()
            report = json.loads((build / "acceptance.json").read_text())
            self.assertFalse(report["completed"])
            self.assertEqual(len(report["checks"]), 1)
            self.assertFalse((build / "verification.json").exists())
            archived = list(build.glob("previous-acceptance-*/verification.json"))
            self.assertEqual(len(archived), 1)
            self.assertEqual(json.loads(archived[0].read_text()), old)
            self.assertFalse((build / "package-verification.json").exists())
            self.assertEqual(json.loads((archived[0].parent / "package-verification.json").read_text()), old)
            self.assertEqual((archived[0].parent / "sdk.log").read_text(), "previous SDK log")
            self.assertTrue(json.loads((archived[0].parent / "acceptance.json").read_text())["completed"])
