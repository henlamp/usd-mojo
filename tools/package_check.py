"""A foreign project consumes an installed package, then relocates and runs it."""

import hashlib
import json
import re
import shutil
import subprocess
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


def check_launcher_primitives(work):
    # Independent reference, including SHA padding boundaries and escaped JSON.
    programs = {}
    for name in ("launcher_hash", "launcher_manifest_contracts"):
        programs[name] = work / name
        subprocess.run(
            [
                "mojo",
                "build",
                "--Werror",
                "-I",
                str(ROOT / "tools"),
                str(ROOT / f"tests/unit/{name}.mojo"),
                "-o",
                str(programs[name]),
            ],
            check=True,
        )
    paths = []
    expected = []
    for size in (0, 1, 55, 56, 63, 64, 65, 127, 128, 4096):
        path = work / f"hash-{size}"
        data = bytes((i * 131 + 17) % 256 for i in range(size))
        path.write_bytes(data)
        paths.append(str(path))
        expected.append(hashlib.sha256(data).hexdigest())
    actual = subprocess.check_output(
        [str(programs["launcher_hash"]), *paths], text=True
    ).splitlines()
    assert actual == expected
    fixture = work / "launcher-json"
    for ensure_ascii in (True, False):
        fixture.write_text(
            json.dumps(
                {"label": "Grüße 🔥", "files_sha256": {"asset": "digest"}},
                ensure_ascii=ensure_ascii,
            )
        )
        assert subprocess.check_output(
            [str(programs["launcher_manifest_contracts"]), str(fixture)], text=True
        ).splitlines() == ["Grüße 🔥", "digest"]
    for text in (
        '{"label":"a","label":"b","files_sha256":{"asset":"digest"}}',
        '{"label":"a","files_sha256":{"asset":"x","asset":"y"}}',
        '{"label":"\\ud800","files_sha256":{"asset":"digest"}}',
        '{"label":"a","files_sha256":{"asset":"digest"}} extra',
    ):
        fixture.write_text(text)
        result = subprocess.run(
            [str(programs["launcher_manifest_contracts"]), str(fixture)],
            capture_output=True,
        )
        assert result.returncode != 0, text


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
        "licenses/oneTBB-LICENSE.txt",
        "licenses/oneTBB-NOTICES.txt",
    ):
        assert (installed / relative).is_file(), relative
    assert not (installed / "docs/evidence").exists()
    assert not (installed / "docs/PACKAGE_README.md").exists()
    check_documentation_links(installed)
    with tempfile.TemporaryDirectory(prefix="foreign-project-", dir=BUILD) as temp:
        parent = Path(temp)
        check_launcher_primitives(parent)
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
        shutil.copy2(ROOT / "tests/integration/installed_consumer.mojo", source)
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
        manifest_path = bad / "manifest.json"
        original = json.loads(manifest_path.read_text())

        def reject(expected):
            result = subprocess.run(
                [
                    str(bad / "usd-mojo-build"),
                    str(moved / "consumer.mojo"),
                    "-o",
                    str(parent / "bad"),
                ],
                text=True,
                capture_output=True,
                check=False,
            )
            assert result.returncode == 2 and expected in result.stderr, result

        for mutant, expected in (
            (dict(original, compiler="unsupported-compiler"), "Compiler mismatch"),
            (
                dict(
                    original,
                    files_sha256=dict(
                        original["files_sha256"], **{"../outside": "0" * 64}
                    ),
                ),
                "escapes",
            ),
            (
                dict(
                    original,
                    files_sha256={
                        k: v
                        for k, v in original["files_sha256"].items()
                        if k != "include/usd_mojo.mojoc"
                    },
                ),
                "missing a core component",
            ),
        ):
            manifest_path.write_text(json.dumps(mutant))
            reject(expected)
        shutil.copy2(installed / "manifest.json", manifest_path)
        with (bad / "include/usd_mojo.mojoc").open("ab") as output:
            output.write(b"corruption")
        reject("integrity mismatch")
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
            "native-sha256-reference",
            "strict-json-escaping-and-duplicate-rejection",
            "manifest-path-escape-and-missing-core-rejection",
        ],
        "scope": "SDK and matching compiler are supplied separately by the locked environment",
    }
    (BUILD / "package-verification.json").write_text(
        json.dumps(report, indent=2) + "\n"
    )
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
