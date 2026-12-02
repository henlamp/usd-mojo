# SPDX-License-Identifier: MIT
from std.sys import argv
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
