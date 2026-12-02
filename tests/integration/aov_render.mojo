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
    if len(argv()) > 2 and argv()[2] == "reject-msaa":
        assert_equal(session.backend(), "Metal")
        var msaa_rejected = False
        try:
            session.read_int_aov_into("primId", MutSpan(ids))
        except e:
            assert_equal(e.kind, UsdErrorKind.unsupported)
            msaa_rejected = True
        assert_true(msaa_rejected)
        for id in ids:
            assert_equal(id, -99)
        print("PASS Metal MSAA integer output rejected before writes")
        return
    session.read_int_aov_into("primId", MutSpan(ids))
    var center = 32 * 96 + 30
    assert_true(isfinite(depth[center]) and depth[center] != depth[0])
    assert_true(ids[center] != ids[0])
    var hit = session.decode_id(ids[center])
    assert_equal(hit.prim_path, "/Cube")
    var calibration = session.calibration()
    assert_equal(calibration.width, 96)
    assert_equal(calibration.height, 64)
    assert_true(
        abs(calibration.fx - 160) < 1e-8 and abs(calibration.fy - 160) < 1e-8
    )
    assert_equal(calibration.cx, 48)
    assert_equal(calibration.cy, 32)
    var metric = List[Float32](length=96 * 64, fill=-99)
    session.read_metric_depth_into(MutSpan(metric))
    assert_true(abs(metric[center] - 4.5) < 0.001)
    assert_true(not isfinite(metric[0]) and metric[0] > 0)
    var segmentation = session.read_segmentation()
    assert_equal(segmentation.labels[0], -1)
    assert_equal(
        segmentation.hits[Int(segmentation.labels[center])].prim_path, "/Cube"
    )
    _texture(session)
    if session.backend() == "Metal":
        assert_equal(ids[0], -1)
    var background_rejected = False
    try:
        _ = session.decode_id(-1)
    except e:
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
        background_rejected = True
    assert_true(background_rejected)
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
    var stale = session.texture_view("color")
    session.configure_aovs([String("color")])
    var stale_rejected = False
    try:
        _ = stale.unsafe_native_handle()
    except e:
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
        stale_rejected = True
    assert_true(stale_rejected)
    rejected = False
    try:
        session.read_int_aov_into("primId", MutSpan(ids))
    except:
        rejected = True
    assert_true(rejected)
    session.close()
    session.close()
    print("PASS typed depth/primID AOVs and error boundaries")


def _texture(session: RenderSession) raises:
    var texture = session.texture_view("color")
    assert_equal(texture.width, 96)
    assert_equal(texture.height, 64)
    assert_true(texture.unsafe_native_handle() != 0)
