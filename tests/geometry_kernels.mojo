# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.collections import ImmSpan, List, MutSpan
from std.sys import argv
from std.testing import assert_equal, assert_true
from usd_mojo import Stage, TimeCode, transform_points_into, UsdErrorKind


def main() raises:
    var stage = Stage(argv()[1])
    var paths = stage.prim_paths()
    var transforms = stage.world_transforms(paths, TimeCode.at(5))
    for i in range(len(paths)):
        var expected = stage.world_transform(paths[i], TimeCode.at(5))
        for j in range(16):
            assert_equal(transforms[i * 16 + j], expected[j])
    var empty = List[String]()
    assert_equal(len(stage.world_transforms(empty)), 0)
    var bad = List[String]([paths[0], String("/Missing")])
    var untouched = List[Float64](length=32, fill=-99)
    var rejected = False
    try:
        stage.world_transforms_into(bad, MutSpan(untouched))
    except e:
        assert_equal(e.kind, UsdErrorKind.not_found)
        rejected = True
    assert_true(rejected)
    for v in untouched:
        assert_equal(v, -99)
    var matrix: List[Float64] = [
        0,
        2,
        0,
        0,
        -1,
        0,
        0,
        0,
        0,
        0,
        3,
        0,
        10,
        -5,
        7,
        1,
    ]
    var points = List[Float32](length=257 * 3, fill=0)
    for i in range(len(points)):
        points[i] = Float32(i % 19 - 9) / 4
    var output = List[Float64](length=len(points), fill=-99)
    transform_points_into(ImmSpan(points), ImmSpan(matrix), MutSpan(output))
    for i in range(257):
        assert_equal(output[3 * i], 10 - Float64(points[3 * i + 1]))
        assert_equal(output[3 * i + 1], 2 * Float64(points[3 * i]) - 5)
        assert_equal(output[3 * i + 2], 3 * Float64(points[3 * i + 2]) + 7)
    var mesh = stage.mesh_snapshot("/World/Robot/Triangle")
    var vertex_output = List[Float64](length=len(mesh.points()), fill=0)
    var world = stage.world_transform("/World/Robot/Triangle")
    transform_points_into(mesh.points(), ImmSpan(world), MutSpan(vertex_output))
    assert_equal(len(vertex_output), 3 * mesh.point_count())
    matrix[15] = 2
    rejected = False
    try:
        transform_points_into(ImmSpan(points), ImmSpan(matrix), MutSpan(output))
    except e:
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
        rejected = True
    assert_true(rejected)
    print("PASS cached transform batch and SIMD affine geometry")
