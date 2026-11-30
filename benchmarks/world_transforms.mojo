# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.collections import List, MutSpan
from std.sys import argv
from std.testing import assert_equal
from std.time import perf_counter
from usd_mojo import (
    Stage,
    RuntimeSceneCache,
    LocalMatrixEdit,
    set_local_matrices,
)


def main() raises:
    var stage = Stage(argv()[1])
    var paths = stage.prim_paths()
    var batch = stage.world_transforms(paths)
    for i in range(len(paths)):
        var single = stage.world_transform(paths[i])
        for j in range(16):
            assert_equal(batch[16 * i + j], single[j])
    comptime runs = 5
    var checksum = Float64(0)
    var start = perf_counter()
    for _ in range(runs):
        for path in paths:
            var matrix = stage.world_transform(path)
            checksum += matrix[12]
    var individual = (perf_counter() - start) * 1000 / runs
    var other = Float64(0)
    start = perf_counter()
    for _ in range(runs):
        stage.world_transforms_into(paths, MutSpan(batch))
        for i in range(len(paths)):
            other += batch[16 * i + 12]
    var grouped = (perf_counter() - start) * 1000 / runs
    assert_equal(checksum, other)
    print(
        "transforms",
        len(paths),
        "individual_ms",
        individual,
        "batched_ms",
        grouped,
    )
    var cache = RuntimeSceneCache(stage)
    var leaf = paths[len(paths) - 1]
    var local: List[Float64] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    set_local_matrices(stage, [LocalMatrixEdit(leaf, local.copy(), .default)])
    _ = cache.refresh(stage)
    var incremental = Float64(0)
    var full = Float64(0)
    for iteration in range(runs):
        local[12] = Float64(iteration + 1)
        set_local_matrices(
            stage, [LocalMatrixEdit(leaf, local.copy(), .default)]
        )
        start = perf_counter()
        var delta = cache.refresh(stage)
        incremental += perf_counter() - start
        assert_equal(delta.rebuilt, False)
        assert_equal(len(delta.dirty_prims), 1)
        start = perf_counter()
        stage.world_transforms_into(paths, MutSpan(batch))
        full += perf_counter() - start
        var matrices = cache.transforms()
        for i in range(len(batch)):
            assert_equal(matrices[i], batch[i])
    print(
        "one_dirty_prim",
        len(paths),
        "incremental_ms",
        incremental * 1000 / runs,
        "full_batch_ms",
        full * 1000 / runs,
    )
