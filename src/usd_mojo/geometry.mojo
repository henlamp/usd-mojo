# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Native geometry kernels over SDK-owned host views."""
from std.algorithm import vectorize
from std.collections import ImmSpan, MutSpan
from std.math import isfinite
from std.sys.info import simd_width_of
from .errors import UsdError


def _disjoint(
    start: UInt, size: UInt, target: UInt, extent: UInt
) raises UsdError:
    if size and extent:
        if (target >= start and target - start < size) or (
            target < start and start - target < extent
        ):
            raise UsdError(.invalid_argument, "Point transform buffers overlap")


def transform_points_into(
    points: ImmSpan[Float32, _],
    matrix: ImmSpan[Float64, _],
    output: MutSpan[Float64, _],
) raises UsdError:
    """Apply a USD affine row-vector matrix to packed XYZ Float32 points.

    The Float64 output retains double-precision matrix arithmetic and stage
    units. Source and output must be disjoint; no stage or SDK calls occur.
    """
    if len(matrix) != 16 or len(points) % 3 or len(output) != len(points):
        raise UsdError(.invalid_argument, "Invalid point or matrix extent")
    if len(output) > 9223372036854775807 // 8:
        raise UsdError(.invalid_argument, "Point transform extent overflow")
    for value in matrix:
        if not isfinite(value):
            raise UsdError(.invalid_data, "Matrix must be finite")
    if matrix[3] != 0 or matrix[7] != 0 or matrix[11] != 0 or matrix[15] != 1:
        raise UsdError(
            .invalid_argument, "Only affine USD matrices are supported"
        )
    _disjoint(
        UInt(points.unsafe_ptr()),
        UInt(len(points) * 4),
        UInt(output.unsafe_ptr()),
        UInt(len(output) * 8),
    )
    _disjoint(
        UInt(matrix.unsafe_ptr()),
        UInt(128),
        UInt(output.unsafe_ptr()),
        UInt(len(output) * 8),
    )
    var source = points.unsafe_ptr()
    var target = output.unsafe_ptr()
    var m = matrix.unsafe_ptr()

    def body[width: Int](i: Int) {var source, var target, var m}:
        var offset = i * 3
        var x = (
            source.unsafe_offset(offset)
            .unsafe_strided_load[width=width](3)
            .cast[DType.float64]()
        )
        var y = (
            source.unsafe_offset(offset + 1)
            .unsafe_strided_load[width=width](3)
            .cast[DType.float64]()
        )
        var z = (
            source.unsafe_offset(offset + 2)
            .unsafe_strided_load[width=width](3)
            .cast[DType.float64]()
        )
        var tx = (
            x * m[unsafe_offset=0]
            + y * m[unsafe_offset=4]
            + z * m[unsafe_offset=8]
            + m[unsafe_offset=12]
        )
        var ty = (
            x * m[unsafe_offset=1]
            + y * m[unsafe_offset=5]
            + z * m[unsafe_offset=9]
            + m[unsafe_offset=13]
        )
        var tz = (
            x * m[unsafe_offset=2]
            + y * m[unsafe_offset=6]
            + z * m[unsafe_offset=10]
            + m[unsafe_offset=14]
        )
        comptime for lane in range(width):
            target[unsafe_offset=offset + lane * 3] = tx[lane]
            target[unsafe_offset=offset + lane * 3 + 1] = ty[lane]
            target[unsafe_offset=offset + lane * 3 + 2] = tz[lane]

    vectorize[simd_width_of[DType.float64]()](len(points) // 3, body)
