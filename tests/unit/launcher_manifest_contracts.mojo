# SPDX-License-Identifier: MIT
from std.sys import argv
from launcher_manifest import read_manifest


def main() raises:
    var manifest = read_manifest(argv()[1])
    print(manifest.field("label", "s"))
    print(manifest.files["asset"])
