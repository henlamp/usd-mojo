"""Install the pinned USD source build into a relocatable Conda prefix."""

import hashlib
import json
import os
import platform
import re
import subprocess
import sys
from pathlib import Path
from config import pins, sdk_version
from generate import generate
from package import copy_documentation, install_launcher


def main():
    root = Path.cwd()
    prefix = Path(os.environ["PREFIX"])
    compiler = subprocess.check_output(["mojo", "--version"], text=True).strip()
    generate(check=True)
    if compiler.split()[1] != pins()["mojo"]:
        raise RuntimeError(f"Unexpected compiler: {compiler}")
    native = root / "native-build"
    command = [
        "cmake",
        "-S",
        "native",
        "-B",
        str(native),
        "-G",
        "Ninja",
        f"-DCMAKE_PREFIX_PATH={prefix}",
        "-DCMAKE_BUILD_TYPE=Release",
    ]
    if sys.platform == "darwin":
        command.append("-DCMAKE_OSX_DEPLOYMENT_TARGET=13.0")
    subprocess.run(command, check=True)
    subprocess.run(["cmake", "--build", str(native), "--parallel", "2"], check=True)
    subprocess.run(
        ["cmake", "--install", str(native), "--prefix", str(prefix)], check=True
    )
    modules = prefix / "lib/mojo"
    modules.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [
            "mojo",
            "precompile",
            "--Werror",
            "src/usd_mojo",
            "-o",
            str(modules / "usd_mojo.mojoc"),
        ],
        check=True,
    )
    share = prefix / "share/usd-mojo"
    share.mkdir(parents=True, exist_ok=True)
    copy_documentation(share)
    executable = prefix / "bin/usd-mojo-build"
    install_launcher(share, executable, compiler, conda=True)
    bridge = (
        prefix
        / "lib"
        / (
            "libusd_mojo_bridge.dylib"
            if sys.platform == "darwin"
            else "libusd_mojo_bridge.so"
        )
    )
    if sys.platform == "darwin":
        loads = subprocess.check_output(["otool", "-l", str(bridge)], text=True)
        for rpath in re.findall(
            r"cmd LC_RPATH\s+cmdsize \d+\s+path (.*?) \(offset", loads
        ):
            if rpath.startswith("/"):
                subprocess.run(
                    ["install_name_tool", "-delete_rpath", rpath, str(bridge)],
                    check=True,
                )
        linked = subprocess.check_output(["otool", "-L", str(bridge)], text=True)
        for dependency in re.findall(
            r"^\s+(\S+) \(compatibility", linked, re.MULTILINE
        ):
            if dependency.startswith("/") and not dependency.startswith(
                ("/usr/lib/", "/System/Library/")
            ):
                subprocess.run(
                    [
                        "install_name_tool",
                        "-change",
                        dependency,
                        "@rpath/" + Path(dependency).name,
                        str(bridge),
                    ],
                    check=True,
                )
        subprocess.run(["codesign", "--force", "--sign", "-", str(bridge)], check=True)
    owned = [modules / "usd_mojo.mojoc", bridge, executable]
    owned.extend(p for p in share.rglob("*") if p.is_file())
    for path in owned:
        if re.search(rb"/(?:Users|home)/[A-Za-z0-9_.-]+/", path.read_bytes()):
            raise RuntimeError(f"Personal build path in {path.relative_to(prefix)}")
    manifest = {
        "format": 1,
        "layout": "conda",
        "version": json.loads((root / "conda.recipe/recipe.yaml").read_text())[
            "package"
        ]["version"],
        "compiler": compiler,
        "system": sys.platform,
        "machine": platform.machine(),
        "sdk_version": sdk_version(prefix),
        "bridge_abi": 2,
        "sdk_bundled": False,
        "files_sha256": {
            str(p.relative_to(prefix)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(owned)
        },
    }
    (share / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


if __name__ == "__main__":
    main()
