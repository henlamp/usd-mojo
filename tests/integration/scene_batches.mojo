# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.sys import argv
from std.testing import assert_equal, assert_true
from std.math import isfinite
from usd_mojo import (
    Stage,
    MeshBatch,
    PhysicsSnapshot,
    ArticulationSnapshot,
    AssetBatch,
    UsdErrorKind,
)


def main() raises:
    var stage = Stage(argv()[1])
    var meshes = MeshBatch(
        stage, "/World", parallel=True, include_surface_data=True
    )
    var serial = MeshBatch(stage, "/World", include_surface_data=True)
    var paths = meshes.paths()
    assert_equal(len(paths), 2)
    assert_equal(len(meshes.sources()), 1)
    assert_equal(len(meshes.points()), 9)
    assert_equal(meshes.point_offsets()[1], 3)
    assert_equal(meshes.face_offsets()[1], 1)
    assert_equal(meshes.index_offsets()[1], 3)
    assert_equal(meshes.normal_interpolations()[0], "constant")
    assert_equal(meshes.uv_interpolations()[0], "faceVarying")
    assert_equal(meshes.normal_offsets()[1], 1)
    assert_equal(meshes.uv_offsets()[1], 3)
    assert_equal(meshes.normals()[2], 1)
    assert_equal(meshes.uvs()[0], 1)
    assert_equal(meshes.uvs()[3], 1)
    assert_equal(meshes.points(), serial.points())
    assert_equal(meshes.face_indices(), serial.face_indices())
    assert_equal(meshes.normals(), serial.normals())
    assert_equal(meshes.uvs(), serial.uvs())
    for i in range(2):
        assert_equal(meshes.geometry_indices()[i], 0)
        assert_equal(paths[i], serial.paths()[i])
        var expected = stage.world_transform(paths[i])
        for j in range(16):
            assert_equal(meshes.transforms()[16 * i + j], expected[j])
    var all_meshes = MeshBatch(stage, "/", parallel=True)
    assert_equal(len(all_meshes.sources()), 2)
    var empty = MeshBatch(stage, "/Material")
    assert_equal(len(empty.points()), 0)
    assert_equal(empty.point_offsets()[0], 0)
    var assets = AssetBatch(
        stage,
        [
            String("runtime_instances.usda"),
            String("batched_scene.usda"),
            String("runtime_instances.usda"),
        ],
        parallel=True,
    )
    var resolved = assets.resolved_paths()
    assert_equal(len(resolved), 3)
    assert_equal(resolved[0], resolved[2])
    assert_true(len(assets.bytes(0)) > 100)
    assert_equal(assets.bytes(0).unsafe_ptr(), assets.bytes(2).unsafe_ptr())
    assert_equal(assets.bytes(0)[0], UInt8(35))
    var serial_assets = AssetBatch(
        stage, [String("runtime_instances.usda"), String("batched_scene.usda")]
    )
    for i in range(2):
        assert_equal(serial_assets.bytes(i), assets.bytes(i))
    var rejected = False
    try:
        _ = AssetBatch(stage, [String("runtime_instances.usda")], byte_budget=1)
    except error:
        assert_equal(error.kind, UsdErrorKind.resource)
        rejected = True
    assert_true(rejected)
    var robot = Stage(argv()[2])
    var physics = PhysicsSnapshot(robot)
    var art = ArticulationSnapshot(physics, "/Robot/Base")
    assert_equal(len(art.bodies()), 2)
    assert_equal(len(art.joints()), 1)
    assert_equal(art.joint_kinds()[0], "RevoluteJoint")
    var base = art.bodies().index(String("/Robot/Base"))
    var arm = art.bodies().index(String("/Robot/Arm"))
    assert_equal(art.parents()[base], -1)
    assert_equal(art.parents()[arm], Int32(base))
    assert_equal(art.parent_joints()[arm], 0)
    assert_equal(art.masses()[base], 3)
    assert_equal(art.masses()[arm], 2)
    assert_equal(art.diagonal_inertias()[3 * base + 2], 3)
    assert_equal(art.axes()[0], 1)
    assert_equal(art.limit_enabled()[5], 1)
    assert_equal(art.limits()[10], -30)
    assert_equal(art.limits()[11], 60)
    assert_equal(art.drive_enabled()[5], 1)
    assert_equal(art.drives()[5 * 5 + 3], 25)
    assert_equal(art.drives()[5 * 5 + 4], 4)
    assert_true(not isfinite(art.limits()[0]))
    var fixed = ArticulationSnapshot(physics, "/FixedRobot/WorldJoint")
    assert_equal(len(fixed.bodies()), 2)
    assert_equal(len(fixed.joints()), 2)
    var fixed_base = fixed.bodies().index(String("/FixedRobot/Base"))
    var fixed_arm = fixed.bodies().index(String("/FixedRobot/Arm"))
    var world_joint = fixed.joints().index(String("/FixedRobot/WorldJoint"))
    var ball = fixed.joints().index(String("/FixedRobot/Ball"))
    assert_equal(fixed.parents()[fixed_base], -1)
    assert_equal(fixed.parent_joints()[fixed_base], Int32(world_joint))
    assert_equal(fixed.body0()[world_joint], -1)
    assert_equal(fixed.body1()[world_joint], Int32(fixed_base))
    assert_equal(fixed.parents()[fixed_arm], Int32(fixed_base))
    assert_equal(fixed.cone_enabled()[ball], 1)
    assert_equal(fixed.cone_limits()[2 * ball], 25)
    assert_equal(fixed.cone_limits()[2 * ball + 1], 45)
    var baked = robot.bake_mesh("/Patch", 1)
    assert_equal(baked.point_count(), 9)
    assert_equal(baked.face_count(), 8)
    assert_equal(len(baked.face_vertex_indices()), 24)
    var center = False
    for i in range(0, len(baked.points()), 3):
        var x = baked.points()[i]
        var y = baked.points()[i + 1]
        assert_equal(baked.points()[i + 2], 0)
        assert_true(x >= 0 and x <= 2 and y >= 0 and y <= 2)
        if x == 1 and y == 1:
            center = True
    assert_true(center)
    var loop = robot.bake_mesh("/LoopPatch", 1)
    assert_equal(loop.point_count(), 6)
    assert_equal(loop.face_count(), 4)
    var hole = robot.bake_mesh("/BilinearHole", 1)
    assert_equal(hole.face_count(), 8)
    var crease = robot.bake_mesh("/Crease", 1)
    var found = False
    for i in range(0, len(crease.points()), 3):
        if (
            crease.points()[i] == 1
            and crease.points()[i + 1] == 0.5
            and crease.points()[i + 2] == 0
        ):
            found = True
    assert_true(found)
    rejected = False
    try:
        _ = robot.bake_mesh("/Patch", 0)
    except error:
        assert_equal(error.kind, UsdErrorKind.invalid_argument)
        rejected = True
    assert_true(rejected)
    var surface_stage = Stage(argv()[3])
    for path in [String("/World/DoubleUV"), String("/World/HalfUV")]:
        var surface = MeshBatch(surface_stage, path, include_surface_data=True)
        assert_equal(len(surface.uvs()), 6)
        assert_equal(surface.uvs()[2], 1)
        assert_equal(surface.uvs()[5], 1)
        assert_equal(surface.uv_interpolations()[0], "vertex")
    var wide = MeshBatch(
        surface_stage, "/World/DoubleUV", include_surface_data=True
    )
    assert_equal(len(wide.normals()), 3)
    assert_equal(wide.normals()[2], 1)
    var blocked = MeshBatch(
        surface_stage, "/World/BlockedUV", include_surface_data=True
    )
    assert_equal(len(blocked.uvs()), 0)
    assert_equal(len(blocked.normals()), 0)
    assert_equal(blocked.uv_interpolations()[0], "")
    assert_equal(blocked.normal_interpolations()[0], "")
    var inherited = MeshBatch(surface_stage, "/Inherited", parallel=True, include_surface_data=True)
    var inherited_serial = MeshBatch(surface_stage, "/Inherited", include_surface_data=True)
    var inherited_paths = inherited.paths()
    var first = inherited_paths.index(String("/Inherited/A/First/M"))
    var second = inherited_paths.index(String("/Inherited/A/Second/M"))
    var other = inherited_paths.index(String("/Inherited/B/First/M"))
    assert_equal(len(inherited.sources()), 3)
    assert_equal(len(inherited.points()), 27)
    assert_equal(inherited.geometry_indices()[first], inherited.geometry_indices()[other])
    assert_equal(inherited.surface_indices()[first], inherited.surface_indices()[second])
    assert_true(inherited.surface_indices()[first] != inherited.surface_indices()[other])
    var sa = Int(inherited.surface_indices()[first])
    var sb = Int(inherited.surface_indices()[other])
    assert_equal(inherited.uvs()[2 * Int(inherited.uv_offsets()[sa])], 0.25)
    assert_equal(inherited.uvs()[2 * Int(inherited.uv_offsets()[sb])], 0.5)
    assert_equal(inherited.normals()[3 * Int(inherited.normal_offsets()[sa])], 1)
    assert_equal(inherited.normals()[3 * Int(inherited.normal_offsets()[sb]) + 1], 1)
    assert_equal(inherited.surface_indices(), inherited_serial.surface_indices())
    assert_equal(inherited.normals(), inherited_serial.normals())
    assert_equal(inherited.uvs(), inherited_serial.uvs())
    print(
        "PASS instance batching, resolver deduplication, rooted articulation"
        " and subdivision"
    )
