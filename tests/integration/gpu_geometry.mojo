# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from max.gpu.host import DeviceContext
from std.collections import ImmSpan, List, MutSpan
from std.sys import argv
from std.testing import assert_true, assert_equal
from std.time import perf_counter
from usd_mojo import Stage, transform_points_into as host_transform
from usd_mojo_max import (
    pack_affine32,
    transform_points_into as device_transform,
)


def check(
    ctx: DeviceContext,
    points: ImmSpan[Float32, _],
    matrix: ImmSpan[Float64, _],
    benchmark: Bool,
) raises:
    var reference = List[Float64](length=len(points), fill=0)
    host_transform(points, matrix, MutSpan(reference))
    var packed = pack_affine32(matrix)
    var source = ctx.enqueue_create_buffer[.float32](len(points))
    var coefficients = ctx.enqueue_create_buffer[.float32](12)
    var output = ctx.enqueue_create_buffer[.float32](len(points))
    ctx.enqueue_copy(dst_buf=source, src=points)
    ctx.enqueue_copy(dst_buf=coefficients, src=ImmSpan(packed))
    ctx.synchronize()
    device_transform(ctx, source, coefficients, output)
    with output.map_to_host() as host:
        for i in range(len(points)):
            assert_true(
                abs(Float64(host[i]) - reference[i])
                <= 1e-5 * (1 + abs(reference[i]))
            )
    var rejected = False
    try:
        device_transform(ctx, source, coefficients, source)
    except:
        rejected = True
    assert_true(rejected)
    if benchmark:
        for _ in range(5):
            device_transform(ctx, source, coefficients, output)
        ctx.synchronize()
        var start = perf_counter()
        for _ in range(30):
            device_transform(ctx, source, coefficients, output)
        ctx.synchronize()
        var gpu_ms = (perf_counter() - start) * 1000 / 30
        start = perf_counter()
        for _ in range(30):
            host_transform(points, matrix, MutSpan(reference))
        var cpu_ms = (perf_counter() - start) * 1000 / 30
        print(
            "points",
            len(points) // 3,
            "cpu_float64_ms",
            cpu_ms,
            "gpu_float32_ms",
            gpu_ms,
        )


def main() raises:
    var stage = Stage(argv()[1])
    var snapshot = stage.mesh_snapshot("/World/Robot/Triangle")
    var world = stage.world_transform("/World/Robot/Triangle")
    var ctx = DeviceContext()
    print("backend", ctx.api())
    check(ctx, snapshot.points(), ImmSpan(world), False)
    var points = List[Float32](length=3 * 262147, fill=0)
    for i in range(len(points)):
        points[i] = Float32(i % 19 - 9) / 4
    check(
        ctx,
        ImmSpan(points),
        ImmSpan(world),
        len(argv()) > 2 and argv()[2] == "--benchmark",
    )
    print("PASS USD mesh and GPU affine transform parity")
