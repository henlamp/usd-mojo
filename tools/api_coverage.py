"""Require that the Mojo tests reach every public function of the library.

Mojo only generates code for reachable functions. An unoptimized object that
imports all tests therefore names what they call, together with its owner.
"""

import json
import re
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from build import BUILD, ROOT
from check_api import snapshot

SOURCES = ("tests/integration", "tests/reference", "tests/unit")
# Implicit lifecycle operations have dedicated escape, move and copy tests.
IMPLICIT = {"__init__", "__deinit__"}


def test_modules(root=ROOT):
    """Library tests; the optional MAX adapter needs another compiler environment."""
    modules = []
    for source in SOURCES:
        for path in sorted((root / source).glob("*.mojo")):
            text = path.read_text()
            imports = re.findall(r"^from (usd_mojo\w*)", text, re.M)
            if "usd_mojo" in imports and "usd_mojo_max" not in imports:
                modules.append(path)
    names = [path.stem for path in modules]
    if len(names) != len(set(names)):
        raise RuntimeError("Test module names must be unique across test folders")
    return modules


def public_functions(root=ROOT):
    declarations = snapshot(root)["declarations"]
    return {
        name
        for name, signatures in declarations.items()
        if any("def " in s for s in signatures) and name.split(".")[-1] not in IMPLICIT
    }


def reached(binary):
    """Map names such as usd_mojo::layers::Layer::save(...) to API names."""
    # Mach-O puts an underscore before each symbol, so there is no word boundary.
    found = re.findall(rb"usd_mojo::(\w+)::(\w+)(?:::(\w+))?[\[(]", binary)
    return {".".join(part.decode() for part in item if part) for item in found}


def compile_names(modules, directory, name, flags, root):
    source = directory / f"{name}.mojo"
    imports = "\n".join(f"import {path.stem}" for path in modules)
    calls = "\n".join(f"    {path.stem}.main()" for path in modules)
    source.write_text(f"{imports}\n\n\ndef main() raises:\n{calls}\n")
    binary = directory / f"{name}.o"
    folders = [str(root / "src"), *(str(root / item) for item in SOURCES)]
    includes = [part for folder in folders for part in ("-I", folder)]
    subprocess.run(
        ["mojo", "build", *flags, "--emit", "object", *includes, str(source)]
        + ["-o", str(binary)],
        check=True,
    )
    return reached(binary.read_bytes())


def check(root=ROOT):
    modules = test_modules(root)
    # Mojo 1.2 cannot lower strided SIMD loads without optimization. Optimized
    # code keeps the names of inlined functions only in its debug information.
    simd = [path for path in modules if "transform_points_into" in path.read_text()]
    plain = [path for path in modules if path not in simd]
    BUILD.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="api-coverage-", dir=BUILD) as temp:
        with ThreadPoolExecutor(2) as pool:
            jobs = [
                pool.submit(compile_names, group, Path(temp), name, flags, root)
                for group, name, flags in (
                    (plain, "plain_tests", ("-O0",)),
                    (simd, "simd_tests", ("-O1", "-g2")),
                )
            ]
            names = set().union(*(job.result() for job in jobs))
    functions = public_functions(root)
    missing = sorted(functions - names)
    if missing:
        raise RuntimeError(f"Public functions without a test: {', '.join(missing)}")
    return {"status": "passed", "functions": len(functions), "tests": len(modules)}


if __name__ == "__main__":
    print(json.dumps(check(), indent=2))
