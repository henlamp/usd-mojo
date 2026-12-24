# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.sys import argv
from std.collections import ImmSpan
from std.memory import bitcast
from std.testing import assert_equal
from usd_mojo import Stage, MeshBatch, PhysicsSnapshot, ArticulationSnapshot


def surface_hash(values: ImmSpan[Float32, _]) -> UInt64:
    var result = UInt64(14695981039346656037)
    for value in values:
        result = (result ^ UInt64(bitcast[DType.uint32](value))) * UInt64(1099511628211)
    return result


def main() raises:
    var stage = Stage(argv()[1])
    var batch = MeshBatch(
        stage, argv()[2], parallel=True, include_surface_data=True
    )
    var paths = batch.paths()
    var normal_modes = batch.normal_interpolations()
    var uv_modes = batch.uv_interpolations()
    for i in range(len(paths)):
        var source = Int(batch.geometry_indices()[i])
        var mesh = stage.mesh_snapshot(paths[i])
        var offset = Int(batch.point_offsets()[source]) * 3
        assert_equal(
            len(mesh.points()),
            Int(
                batch.point_offsets()[source + 1]
                - batch.point_offsets()[source]
            )
            * 3,
        )
        for j in range(len(mesh.points())):
            assert_equal(mesh.points()[j], batch.points()[offset + j])
        var matrix = stage.world_transform(paths[i])
        for j in range(16):
            assert_equal(matrix[j], batch.transforms()[i * 16 + j])
        var surface = Int(batch.surface_indices()[i])
        var n0 = Int(batch.normal_offsets()[surface])
        var n1 = Int(batch.normal_offsets()[surface + 1])
        var u0 = Int(batch.uv_offsets()[surface])
        var u1 = Int(batch.uv_offsets()[surface + 1])
        print(String("SURFACE\t", paths[i], "\t", surface, "\t", normal_modes[surface],
                     "\t", n1-n0, "\t", surface_hash(batch.normals()[3*n0:3*n1]),
                     "\t", uv_modes[surface], "\t", u1-u0, "\t", surface_hash(batch.uvs()[2*u0:2*u1])))
    print(
        String(
            "MESH\t",
            len(paths),
            "\t",
            len(batch.sources()),
            "\t",
            len(batch.points()) // 3,
            "\t",
            len(batch.face_counts()),
            "\t",
            len(batch.normals()) // 3,
            "\t",
            len(batch.uvs()) // 2,
        )
    )
    if len(argv()) > 3:
        var physics = PhysicsSnapshot(stage, check_issues=True)
        for issue in physics.issues():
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
        var art = ArticulationSnapshot(physics, argv()[3])
        var bodies = art.bodies()
        var joints = art.joints()
        for i in range(len(bodies)):
            var parent = Int(art.parents()[i])
            print(
                String(
                    "BODY\t",
                    bodies[i],
                    "\t",
                    bodies[parent] if parent >= 0 else "",
                )
            )
        for i in range(len(joints)):
            var a = Int(art.body0()[i])
            var b = Int(art.body1()[i])
            print(
                String(
                    "JOINT\t",
                    joints[i],
                    "\t",
                    bodies[a] if a >= 0 else "",
                    "\t",
                    bodies[b] if b >= 0 else "",
                )
            )
