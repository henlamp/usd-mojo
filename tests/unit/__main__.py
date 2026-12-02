"""Run the infrastructure unit suite and record its actual result."""

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from build import BUILD, ROOT
from evidence import source_hash


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.discover(str(Path(__file__).parent))
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    BUILD.mkdir(parents=True, exist_ok=True)
    (BUILD / "release-gate-tests.json").write_text(json.dumps({
        "completed": result.wasSuccessful(),
        "source_sha256": source_hash(ROOT),
        "tests": result.testsRun,
    }, indent=2) + "\n")
    raise SystemExit(not result.wasSuccessful())
