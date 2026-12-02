# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from max.gpu.host import DeviceContext
from std.sys import argv
from std.testing import assert_equal
from std.time import perf_counter
from usd_mojo import (
    Stage,
    MeshBatch,
    PhysicsSnapshot,
    ArticulationSnapshot,
    LocalMatrixEdit,
    set_local_matrices,
)
from usd_mojo_max import DeviceSceneBuffers, DeviceArticulationBuffers


def main() raises:
    var ctx = DeviceContext()
    var stage = Stage(argv()[1])
    var batch = MeshBatch(stage, "/World", include_surface_data=True)
    var start = perf_counter()
    var device = DeviceSceneBuffers(ctx, batch)
    var upload_ms = (perf_counter() - start) * 1000
    with device.points.map_to_host() as values:
        for i in range(len(values)):
            assert_equal(values[i], batch.points()[i])
    with device.geometry_indices.map_to_host() as values:
        assert_equal(values[0], 0)
        assert_equal(values[1], 0)
    with device.surface_indices.map_to_host() as values:
        assert_equal(values[0], batch.surface_indices()[0])
        assert_equal(values[1], batch.surface_indices()[1])
    with device.point_offsets.map_to_host() as values:
        assert_equal(values[1], 3)
    with device.uvs.map_to_host() as values:
        for i in range(len(values)):
            assert_equal(values[i], batch.uvs()[i])
    var points_address = UInt(device.points.unsafe_ptr())
    var matrices_address = UInt(device.transforms.unsafe_ptr())
    var matrix: List[Float64] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 5, 0, 0, 1]
    set_local_matrices(stage, [LocalMatrixEdit("/World/A", matrix^, .default)])
    var updated = MeshBatch(stage, "/World")
    start = perf_counter()
    device.update_transforms_from(stage)
    var update_ms = (perf_counter() - start) * 1000
    assert_equal(UInt(device.points.unsafe_ptr()), points_address)
    assert_equal(UInt(device.transforms.unsafe_ptr()), matrices_address)
    with device.transforms.map_to_host() as values:
        for i in range(len(values)):
            assert_equal(values[i], Float32(updated.transforms()[i]))
        assert_equal(values[12], 5)
    var robot = Stage(argv()[2])
    var parsed = PhysicsSnapshot(robot)
    var articulation = ArticulationSnapshot(parsed, "/Robot/Base")
    var gpu_art = DeviceArticulationBuffers(ctx, articulation)
    with gpu_art.parents.map_to_host() as values:
        for i in range(len(values)):
            assert_equal(values[i], articulation.parents()[i])
    with gpu_art.drives.map_to_host() as values:
        assert_equal(values[28], 25)
    var empty = MeshBatch(stage, "/Material")
    var empty_device = DeviceSceneBuffers(ctx, empty)
    assert_equal(len(empty_device.points), 0)
    assert_equal(len(empty_device.transforms), 0)
    var surface_stage = Stage(argv()[3])
    var inherited = MeshBatch(surface_stage, "/Inherited", include_surface_data=True)
    var inherited_device = DeviceSceneBuffers(ctx, inherited)
    with inherited_device.surface_indices.map_to_host() as values:
        for i in range(len(values)):
            assert_equal(values[i], inherited.surface_indices()[i])
    with inherited_device.uvs.map_to_host() as values:
        for i in range(len(values)):
            assert_equal(values[i], inherited.uvs()[i])
    print(
        "PASS device scene buffers",
        ctx.api(),
        "upload_ms",
        upload_ms,
        "update_ms",
        update_ms,
    )
