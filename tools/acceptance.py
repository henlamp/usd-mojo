"""Execute a complete candidate acceptance without concealing failed or emulated runs."""

import argparse
import hashlib
import json
import platform
import subprocess
import sys
import tempfile
from pathlib import Path

from build import BUILD, ROOT
from evidence import source_hash

CHECKS = (
    ("sdk", "verification.json", "tools/check.py"),
    ("hardening", "hardening.json", "tools/hardening.py"),
    ("applications", "applications/acceptance.json", "tools/applications_check.py"),
    ("workloads", "workloads/acceptance.json", "tools/workloads_check.py"),
    ("release_gate_tests", "release-gate-tests.json", "tests/unit"),
    ("native_benchmark", "native-benchmarks/benchmark.json", "benchmarks/native_views.py"),
    ("sdk_benchmark", "benchmarks/benchmark.json", "benchmarks/run.py"),
    ("scene_handoff_benchmark", "scene-benchmarks/benchmark.json", "benchmarks/scene_handoff.py"),
    ("mutation_array_benchmark", "mutation-array-benchmarks/benchmark.json", "benchmarks/mutations_and_arrays.py"),
    ("package", "package-verification.json", "tools/package_check.py"),
)
EXPECTED_CHECKS = {name: artifact for name, artifact, _ in CHECKS}


def archive_previous():
    paths = [BUILD / "acceptance.json"]
    for name, artifact, _ in CHECKS:
        paths.extend((BUILD / artifact, BUILD / f"{name}.log"))
    existing = [path for path in paths if path.is_file()]
    if not existing:
        return
    previous = Path(tempfile.mkdtemp(prefix="previous-acceptance-", dir=BUILD))
    for path in existing:
        destination = previous / path.relative_to(BUILD)
        destination.parent.mkdir(parents=True, exist_ok=True)
        path.replace(destination)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--execution-kind", choices=["native", "rosetta"], required=True
    )
    parser.add_argument("--asset", type=Path, action="append", default=[])
    parser.add_argument("--corpus", type=Path)
    args = parser.parse_args()
    BUILD.mkdir(parents=True, exist_ok=True)
    initial = source_hash(ROOT)
    report = {
        "completed": False,
        "source_sha256": initial,
        "execution_kind": args.execution_kind,
        "system": sys.platform,
        "machine": platform.machine(),
        "checks": {},
    }
    target = BUILD / "acceptance.json"

    def save():
        temporary = target.with_suffix(".json.tmp")
        temporary.write_text(json.dumps(report, indent=2) + "\n")
        temporary.replace(target)

    archive_previous()
    save()
    extra_args = {
        "applications": [item for path in args.asset for item in ("--asset", str(path))],
        "workloads": ["--corpus", str(args.corpus)] if args.corpus else [],
        "sdk_benchmark": ["--build-dir", str(BUILD / "benchmarks"), "--small"],
    }
    try:
        report["compiler"] = subprocess.check_output(["mojo", "--version"], text=True).strip()
        for name, artifact, script in CHECKS:
            log = BUILD / f"{name}.log"
            with log.open("w") as output:
                result = subprocess.run(
                    [sys.executable, script, *extra_args.get(name, ())],
                    cwd=ROOT,
                    stdout=output,
                    stderr=subprocess.STDOUT,
                    check=False,
                    timeout=3600,
                )
            entry = {
                "exit_code": result.returncode,
                "log_sha256": hashlib.sha256(log.read_bytes()).hexdigest(),
            }
            report["checks"][name] = entry
            save()
            if result.returncode:
                raise RuntimeError(f"{name} failed: {log}")
            data = json.loads((BUILD / artifact).read_text())
            if not (data.get("status") == "passed" or data.get("completed") is True):
                raise RuntimeError(f"{name}: incomplete report")
            digest = data.get(
                "source_sha256", data.get("manifest", {}).get("source_sha256")
            )
            if digest != initial:
                raise RuntimeError(f"{name}: source identity mismatch: {digest} != {initial}")
            entry["artifact"] = artifact
            entry["artifact_sha256"] = hashlib.sha256(
                (BUILD / artifact).read_bytes()
            ).hexdigest()
            print(name + ": passed", flush=True)
        if source_hash(ROOT) != initial:
            raise RuntimeError("Source/config/checks changed during acceptance")
        report["completed"] = True
    except Exception as error:
        report["error"] = str(error)
        raise
    finally:
        save()


if __name__ == "__main__":
    main()
