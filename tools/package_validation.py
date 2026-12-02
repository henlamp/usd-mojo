"""Independent Python reference for native launcher package validation."""

import hashlib
import platform
import re
import subprocess
import sys
from pathlib import Path


def validate(root: Path, prefix: Path, manifest):
    if manifest["format"] != 1:
        raise ValueError("Unsupported package manifest format")
    compiler = subprocess.check_output(["mojo", "--version"], text=True).strip()
    if compiler != manifest["compiler"]:
        raise ValueError(
            f"Compiler mismatch: package requires {manifest['compiler']}; active {compiler}"
        )
    if (sys.platform, platform.machine()) != (manifest["system"], manifest["machine"]):
        raise ValueError("Package platform mismatch; use a package built for this host")
    for relative, wanted in manifest["files_sha256"].items():
        path = (root / relative).resolve()
        if not path.is_relative_to(root.resolve()):
            raise ValueError("Package manifest path escapes its directory")
        if hashlib.sha256(path.read_bytes()).hexdigest() != wanted:
            raise ValueError(f"Package integrity mismatch: {relative}")
    header = prefix / "include/pxr/pxr.h"
    version = re.search(r"#define\s+PXR_VERSION\s+(\d+)", header.read_text())
    if not version or int(version[1]) != manifest["sdk_version"]:
        raise ValueError(
            f"SDK mismatch: package requires OpenUSD {manifest['sdk_version']}"
        )
    if manifest.get("sdk_materialx") and not any(
        (prefix / "lib" / ("libusd_usdMtlx" + extension)).is_file()
        for extension in (".dylib", ".so")
    ):
        raise ValueError("This archive requires a MaterialX-enabled OpenUSD SDK")
    if manifest.get("optional_sdk_sha256"):
        identity = prefix / "usd-mojo-sdk.json"
        if (
            not identity.is_file()
            or hashlib.sha256(identity.read_bytes()).hexdigest()
            != manifest["optional_sdk_sha256"]
        ):
            raise ValueError("Optional SDK source/patch identity mismatch")
    return manifest
