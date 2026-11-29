# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.collections import MutSpan
from std.math import isfinite
from std.sys import argv
from std.testing import assert_equal, assert_true
from usd_mojo import Stage, TimeCode, UsdErrorKind
from usd_mojo.imaging import RenderSession


def main() raises:
    var stage = Stage(argv()[1])
    var session = RenderSession(stage, 96, 64)
    print("RENDER_BACKEND", session.backend())
    print("RENDERER_PLUGIN", session.renderer())
    var names = session.available_aovs()
    print("AOVS", names)
    assert_true("depth" in names and "primId" in names)
    var selected: List[String] = ["color", "depth", "primId"]
    if "Neye" in names:
        selected.append("Neye")
    session.configure_aovs(selected)
    session.render("/Camera", TimeCode.at(0), lighting=False)
    var depth = List[Float32](length=96 * 64, fill=-99)
    var ids = List[Int32](length=96 * 64, fill=-99)
    assert_equal(session.aov_info("depth").component_type, "float32")
    assert_equal(session.aov_info("depth").channels, 1)
    assert_equal(session.aov_info("primId").component_type, "int32")
    session.read_float_aov_into("depth", MutSpan(depth))
    session.read_int_aov_into("primId", MutSpan(ids))
    var center = 32 * 96 + 30
    assert_true(isfinite(depth[center]) and depth[center] != depth[0])
    assert_true(ids[center] != ids[0])
    var color = session.readback()
    assert_true(color.pixels()[4 * center + 3] > 0.5)
    if "Neye" in selected:
        var info = session.aov_info("Neye")
        print("NORMAL", info.component_type, info.channels)
        if info.component_type != "other":
            var normals = List[Float32](
                length=96 * 64 * info.channels, fill=-99
            )
            session.read_float_aov_into("Neye", MutSpan(normals))
            var offset = center * info.channels
            print(
                "NORMAL_SAMPLE",
                normals[offset],
                normals[offset + 1],
                normals[offset + 2],
            )
            assert_true(abs(normals[offset + 2]) > 0.9)
    var short = List[Float32](length=1, fill=-99)
    var rejected = False
    try:
        session.read_float_aov_into("depth", MutSpan(short))
    except e:
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
        rejected = True
    assert_true(rejected)
    assert_equal(short[0], -99)
    session.configure_aovs([String("color")])
    rejected = False
    try:
        session.read_int_aov_into("primId", MutSpan(ids))
    except:
        rejected = True
    assert_true(rejected)
    print("PASS typed depth/primID AOVs and error boundaries")
