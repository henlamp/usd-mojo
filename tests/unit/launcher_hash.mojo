# SPDX-License-Identifier: MIT
from std.sys import argv
from launcher_sha import sha256_file


def main() raises:
    for path in argv()[1:]:
        print(sha256_file(path))
