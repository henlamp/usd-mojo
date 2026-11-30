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


def main() raises:
    var stage = Stage(argv()[1])
    var cache = RuntimeSceneCache(stage, include_instance_proxies=True)
    var second = RuntimeSceneCache(stage, include_instance_proxies=True)
    var paths = cache.paths()
    var sources = cache.geometry_sources()
    var a = index_of(paths, "/World/A/Triangle")
    var b = index_of(paths, "/World/B/Triangle")
    assert_true(sources[a].byte_length() > 0)
    assert_equal(sources[a], sources[b])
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
    print(
        "PASS incremental runtime transforms, material invalidation and"
        " prototype reuse across independent consumers and skipped polls"
    )
