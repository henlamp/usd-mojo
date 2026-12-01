"""A foreign project consumes an installed package, then relocates and runs it."""

import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import urlsplit

from build import BUILD, ROOT
from package import package, compile_installed
from pxr import Usd


def check_documentation_links(installed):
    documents = [*installed.glob("*.md"), *(installed / "docs").glob("*.md")]
    for path in documents:
        text = re.sub(
            r"^```[^\n]*\n.*?^```[^\n]*$", "", path.read_text(), flags=re.M | re.S
        )
        text = re.sub(r"`[^`\n]+`", "", text)
        for link in re.findall(r"\[[^\]\n]+\]\(([^)\s]+)\)", text):
            target = urlsplit(link)
            if target.scheme or not target.path:
                continue
            resolved = (path.parent / target.path).resolve()
            assert (
                resolved.is_relative_to(installed.resolve()) and resolved.is_file()
            ), (path, link)


def main():
    installed = package()
    # Documentation advertised by the package must be usable after extraction.
    for relative in (
        "README.md",
        "docs/API.md",
        "docs/VALIDATION.md",
        "CHANGELOG.md",
        "licenses/OpenUSD-LICENSE.txt",
        "licenses/OpenUSD-NOTICE.txt",
    ):
        assert (installed / relative).is_file(), relative
    assert not (installed / "docs/evidence").exists()
    assert not (installed / "docs/PACKAGE_README.md").exists()
    check_documentation_links(installed)
    with tempfile.TemporaryDirectory(prefix="foreign-project-", dir=BUILD) as temp:
        parent = Path(temp)
        project = parent / "original"
        shutil.copytree(installed, project / "vendor/usd-mojo")
        examples = re.findall(
            r"^```mojo\n(.*?)^```", (ROOT / "README.md").read_text(), re.M | re.S
        )
        assert len(examples) == 1
        example = project / "example.mojo"
        example.write_text(examples[0])
        compile_installed(project / "vendor/usd-mojo", example, project / "bin/example")
        subprocess.run([str(project / "bin/example")], cwd=project, check=True)
        scene = Usd.Stage.Open(str(project / "scene.usda"))
        assert scene and scene.GetPrimAtPath("/World/Cube").GetTypeName() == "Cube"
        source = project / "consumer.mojo"
        source.write_text("""from std.sys import argv
from std.testing import assert_equal
from usd_mojo import Stage, SchemaSnapshot, SceneSnapshot

def main() raises:
    var args = argv()
    var stage = Stage(args[1])
    assert_equal(stage.mesh("/World/Robot/Triangle").point_count(), 3)
    var schema = SchemaSnapshot(stage, "/World/Robot/Triangle")
    assert_equal(len(schema.value("points").numbers), 9)
    var frozen = SceneSnapshot(stage)
    assert_equal(len(frozen.transforms()), len(frozen.paths()) * 16)
    print("PASS independent relocated package")
""")
        for path in (ROOT / "tests/fixtures").glob("*.usda"):
            shutil.copy2(path, project / path.name)
        compile_installed(project / "vendor/usd-mojo", source, project / "bin/consumer")
        subprocess.run(
            [str(project / "bin/consumer"), str(project / "composed.usda")], check=True
        )
        moved = parent / "relocated project with spaces"
        project.rename(moved)
        subprocess.run(
            [str(moved / "bin/consumer"), str(moved / "composed.usda")], check=True
        )
        bad = parent / "invalid-package"
        shutil.copytree(installed, bad)
        manifest = json.loads((bad / "manifest.json").read_text())
        manifest["compiler"] = "unsupported-compiler"
        (bad / "manifest.json").write_text(json.dumps(manifest))
        result = subprocess.run(
            [
                sys.executable,
                str(bad / "compile.py"),
                str(moved / "consumer.mojo"),
                "-o",
                str(parent / "bad"),
            ],
            text=True,
            capture_output=True,
            check=False,
        )
        assert result.returncode == 2 and "Compiler mismatch" in result.stderr, result
        shutil.copy2(installed / "manifest.json", bad / "manifest.json")
        with (bad / "include/usd_mojo.mojoc").open("ab") as output:
            output.write(b"corruption")
        result = subprocess.run(
            [
                sys.executable,
                str(bad / "compile.py"),
                str(moved / "consumer.mojo"),
                "-o",
                str(parent / "bad"),
            ],
            text=True,
            capture_output=True,
            check=False,
        )
        assert result.returncode == 2 and "integrity mismatch" in result.stderr, result
    report = {
        "status": "passed",
        "package": installed.name,
        "manifest": json.loads((installed / "manifest.json").read_text()),
        "checks": [
            "packaged-api-and-license-documents",
            "packaged-documentation-links",
            "readme-example",
            "foreign-project-no-source-imports",
            "run-before-and-after-relocation",
            "spaces-in-package-path",
            "compiler-mismatch-rejection",
            "integrity-rejection",
        ],
        "scope": "SDK and matching compiler are supplied separately by the locked environment",
    }
    (BUILD / "package-verification.json").write_text(
        json.dumps(report, indent=2) + "\n"
    )
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
