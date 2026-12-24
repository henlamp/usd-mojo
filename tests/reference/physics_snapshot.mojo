# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.sys import argv
from std.testing import assert_true
from usd_mojo import Stage, PhysicsSnapshot


def retained(path: String) raises -> PhysicsSnapshot:
    var stage = Stage(path)
    return PhysicsSnapshot(stage, check_issues=True)


def main() raises:
    var snapshot = retained(argv()[1])
    var records = snapshot.descriptors()
    assert_true(len(records) > 0)
    for issue in snapshot.issues():
        print(
            String(
                "ISSUE\t",
                issue.path,
                "\t",
                issue.property,
                "\t",
                issue.severity,
                "\t",
                issue.code,
            )
        )
    for i in range(len(records)):
        var info = records[i].copy()
        print(
            String(
                "RECORD\t", info.path, "\t", info.kind, "\t", Int(info.valid)
            )
        )
        for name in snapshot.field_names(i):
            var value = snapshot.value(i, name)
            print(
                String(
                    "FIELD\t",
                    info.path,
                    "\t",
                    info.kind,
                    "\t",
                    name,
                    "\t",
                    value.type_name,
                )
            )
            for number in value.numbers:
                print(
                    String(
                        "NUM\t",
                        info.path,
                        "\t",
                        info.kind,
                        "\t",
                        name,
                        "\t",
                        number,
                    )
                )
            for number in value.integers:
                print(
                    String(
                        "NUM\t",
                        info.path,
                        "\t",
                        info.kind,
                        "\t",
                        name,
                        "\t",
                        number,
                    )
                )
        for name in snapshot.link_names(i):
            for path in snapshot.links(i, name):
                print(
                    String(
                        "LINK\t",
                        info.path,
                        "\t",
                        info.kind,
                        "\t",
                        name,
                        "\t",
                        path,
                    )
                )
