# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.sys import argv
from std.testing import assert_equal, assert_true
from usd_mojo import (
    Stage,
    RuntimeSceneCache,
    LocalMatrixEdit,
    set_local_matrices,
    TimeCode,
    Value,
    ChangeSet,
    poll_changes,
)


def index_of(paths: List[String], name: String) raises -> Int:
    for i in range(len(paths)):
        if paths[i] == name:
            return i
    raise Error("Missing runtime path")


def matrix(x: Float64) -> List[Float64]:
    return [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, 0, 0, 1]


def check_material_consumers(filename: String) raises:
    """Every way to use a material must mark the prims that use it."""
    var stage = Stage(filename)
    var cache = RuntimeSceneCache(stage, include_instance_proxies=True)
    var edits: List[String] = ["/World/Paint", "/World/Network", "/Source/Paint"]
    var expected: List[List[String]] = [
        [
            "/World/All",
            "/World/Full",
            "/World/Physics",
            "/World/Parts",
            "/World/Parts/Face",
        ],
        ["/World/Shared"],
        ["/World/A/Mesh", "/World/B/Mesh"],
    ]
    for i in range(len(edits)):
        stage.set_value(
            edits[i], "inputs:amount", Value.floating("float", [Float64(i + 2)])
        )
        var delta = cache.refresh(stage)
        assert_true(not delta.rebuilt)
        for path in expected[i]:
            assert_true(path in delta.dirty_prims, path)
        assert_true("/World/Plain" not in delta.dirty_prims or i == 1)


def main() raises:
    check_material_consumers(argv()[2])
    var stage = Stage(argv()[1])
    var cache = RuntimeSceneCache(stage, include_instance_proxies=True)
    var second = RuntimeSceneCache(stage, include_instance_proxies=True)
    var paths = cache.paths()
    var sources = cache.geometry_sources()
    var a = index_of(paths, "/World/A/Triangle")
    var b = index_of(paths, "/World/B/Triangle")
    assert_true(sources[a].byte_length() > 0)
    assert_equal(sources[a], sources[b])
    assert_equal(len(cache.types()), len(paths))
    for i in range(len(paths)):
        assert_equal(cache.types()[i], stage.prim_type(paths[i]))
    set_local_matrices(
        stage,
        [
            LocalMatrixEdit("/World/A", matrix(2), .default),
            LocalMatrixEdit("/World/B", matrix(3), .default),
        ],
    )
    _ = cache.refresh(stage)
    var parallel_delta = second.refresh(stage)
    assert_true(not parallel_delta.rebuilt)
    assert_equal(second.transforms()[16 * a + 12], 2)
    assert_equal(second.transforms()[16 * b + 12], 3)
    var first_poll = poll_changes(stage)
    assert_true(len(first_poll.changed) + len(first_poll.resynced) > 0)
    assert_equal(len(poll_changes(stage).changed), 0)
    set_local_matrices(
        stage, [LocalMatrixEdit("/World/A", matrix(5), .default)]
    )
    _ = poll_changes(stage)
    var delta = cache.refresh(stage)
    assert_true(not delta.rebuilt)
    assert_true("/World/A/Triangle" in delta.dirty_prims)
    assert_true("/World/B/Triangle" not in delta.dirty_prims)
    paths = cache.paths()
    assert_equal(
        cache.transforms()[16 * index_of(paths, "/World/A/Triangle") + 12], 5
    )
    assert_equal(
        cache.transforms()[16 * index_of(paths, "/World/B/Triangle") + 12], 3
    )
    stage.set_value(
        "/Material/Surface",
        "inputs:roughness",
        Value.floating("float", [Float64(0.8)]),
    )
    delta = cache.refresh(stage)
    assert_true(not delta.rebuilt)
    assert_true(
        "/World/A/Triangle" in delta.dirty_prims
        and "/World/B/Triangle" in delta.dirty_prims
    )
    assert_equal(len(cache.refresh(stage).dirty_prims), 0)
    # An unchanged stage keeps the values; a new time still re-evaluates.
    var before = cache.transforms()[16 * a + 12]
    delta = cache.refresh(stage)
    assert_true(not delta.rebuilt and len(delta.dirty_prims) == 0)
    assert_equal(cache.transforms()[16 * a + 12], before)
    assert_true(len(cache.refresh(stage, TimeCode.at(1)).dirty_prims) > 0)
    assert_equal(len(cache.refresh(stage, TimeCode.at(1)).dirty_prims), 0)
    _ = cache.refresh(stage)
    # A caller can miss entire polls or supply a partial notice set. The native
    # cache uses its own generation, so both earlier and later edits are visible.
    set_local_matrices(
        stage, [LocalMatrixEdit("/World/A", matrix(7), .default)]
    )
    _ = poll_changes(stage)
    set_local_matrices(
        stage, [LocalMatrixEdit("/World/B", matrix(8), .default)]
    )
    var latest = poll_changes(stage)
    var skipped = second.apply_changes(stage, latest)
    assert_true(
        "/World/A/Triangle" in skipped.dirty_prims
        and "/World/B/Triangle" in skipped.dirty_prims
    )
    assert_equal(second.transforms()[16 * a + 12], 7)
    assert_equal(second.transforms()[16 * b + 12], 8)
    var incomplete = ChangeSet(
        latest.generation, False, List[String](), List[String]()
    )
    _ = cache.apply_changes(stage, incomplete)
    assert_equal(cache.transforms()[16 * a + 12], 7)
    assert_equal(cache.transforms()[16 * b + 12], 8)
    stage.set_value(
        "/Asset/Link",
        "xformOp:translate",
        Value.floating("double3", [Float64(5), 0, 0]),
    )
    var instance_delta = cache.refresh(stage)
    assert_true(not instance_delta.rebuilt)
    for path in [
        String("/World/A/Link"),
        String("/World/B/Link"),
        String("/World/A/Link/Nested/Tip"),
        String("/World/B/Link/Nested/Tip"),
    ]:
        var index = index_of(cache.paths(), path)
        assert_true(path in instance_delta.dirty_prims)
        var expected = stage.world_transform(path)
        for j in range(16):
            assert_equal(cache.transforms()[16 * index + j], expected[j])
    print(
        "PASS incremental runtime transforms, material invalidation and"
        " prototype reuse across independent consumers and skipped polls"
    )
