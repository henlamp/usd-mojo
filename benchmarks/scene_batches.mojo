# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from max.gpu.host import DeviceContext
from std.sys import argv
from std.testing import assert_equal
from std.time import perf_counter
from usd_mojo import Stage, MeshBatch
from usd_mojo_max import DeviceSceneBuffers


def main() raises:
    var stage = Stage(argv()[1])
    var serial = MeshBatch(stage, "/World")
    var parallel = MeshBatch(stage, "/World", parallel=True)
    assert_equal(serial.paths(), parallel.paths())
    assert_equal(serial.sources(), parallel.sources())
    assert_equal(serial.points(), parallel.points())
    assert_equal(serial.face_indices(), parallel.face_indices())
    assert_equal(serial.transforms(), parallel.transforms())
    var serial_ms = 0.0
    var parallel_ms = 0.0
    for _ in range(10):
        var start = perf_counter()
        var s = MeshBatch(stage, "/World")
        serial_ms += (perf_counter() - start) * 100
        assert_equal(len(s.points()), len(serial.points()))
        start = perf_counter()
        var p = MeshBatch(stage, "/World", parallel=True)
        parallel_ms += (perf_counter() - start) * 100
        assert_equal(len(p.points()), len(serial.points()))
    var ctx = DeviceContext()
    var start = perf_counter()
    var device = DeviceSceneBuffers(ctx, parallel)
    var upload_ms = (perf_counter() - start) * 1000
    start = perf_counter()
    for _ in range(30):
        device.update_transforms_from(stage)
    var update_ms = (perf_counter() - start) * 1000 / 30
    print(
        "mesh_instances",
        len(serial.paths()),
        "unique_meshes",
        len(serial.sources()),
        "points",
        len(serial.points()) // 3,
        "serial_ms",
        serial_ms,
        "parallel_ms",
        parallel_ms,
        "device_upload_ms",
        upload_ms,
        "transform_refresh_ms",
        update_ms,
        "backend",
        ctx.api(),
    )
