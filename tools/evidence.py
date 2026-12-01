"""Reproducible identity of library code, executable checks and pinned config."""

import hashlib
from pathlib import Path

SCOPE = "library, checks, packaged documentation and licenses, pinned configuration, Conda recipe and CI workflows; sorted relative path then file bytes"


def source_hash(root: Path):
    sources = [
        root / "pixi.toml",
        root / "pixi.lock",
        root / "README.md",
        root / "CHANGELOG.md",
        root / "LICENSE",
        root / "THIRD_PARTY_NOTICES.md",
    ]
    sources.extend((root / "docs").glob("*.md"))
    sources.extend(p for p in (root / "licenses").rglob("*") if p.is_file())
    sources.extend((root / ".github/workflows").glob("*.yml"))
    sources.extend(p for p in (root / "conda.recipe").rglob("*") if p.is_file())
    for component in (
        "src",
        "native",
        "tests",
        "examples",
        "tools",
        "benchmarks",
        "accelerators",
    ):
        sources.extend(
            p
            for p in (root / component).rglob("*")
            if p.is_file()
            and p.suffix
            in {
                ".mojo",
                ".cpp",
                ".py",
                ".usda",
                ".toml",
                ".txt",
                ".h",
                ".json",
                ".inc",
                ".mtlx",
                ".mm",
                ".patch",
            }
        )
    result = hashlib.sha256()
    for path in sorted(sources):
        result.update(str(path.relative_to(root)).encode())
        result.update(path.read_bytes())
    return result.hexdigest()
