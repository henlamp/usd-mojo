# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Optional MAX geometry operations; the OpenUSD core has no MAX dependency."""
from max.gpu import global_idx
from max.gpu.host import DeviceBuffer, DeviceContext
from std.collections import ImmSpan, List, MutSpan
from std.math import isfinite
from std.memory import Pointer
from usd_mojo import MeshBatch, ArticulationSnapshot, Stage, TimeCode


def pack_affine32(matrix: ImmSpan[Float64, _]) raises -> List[Float32]:
    """Pack a USD affine matrix into 12 explicit Float32 row-vector coefficients.
    """
    if (
        len(matrix) != 16
        or matrix[3] != 0
        or matrix[7] != 0
        or matrix[11] != 0
        or matrix[15] != 1
    ):
        raise Error("Expected a USD affine matrix")
    var result = List[Float32](capacity=12)
    for row in range(4):
        for col in range(3):
            var value = Float32(matrix[row * 4 + col])
            if not isfinite(value):
                raise Error("Matrix coefficient outside finite Float32")
            result.append(value)
    return result^


def _affine_points(
    points: Pointer[Float32, MutAnyOrigin],
    coefficients: Pointer[Float32, MutAnyOrigin],
    output: Pointer[Float32, MutAnyOrigin],
    count: Int64,
):
    var i = global_idx.x
    if i >= Int(count):
        return
    var p = i * 3
    var x = points[unsafe_offset=p]
    var y = points[unsafe_offset=p + 1]
    var z = points[unsafe_offset=p + 2]
    for col in range(3):
        output[unsafe_offset=p + col] = (
            x * coefficients[unsafe_offset=col]
            + y * coefficients[unsafe_offset=3 + col]
            + z * coefficients[unsafe_offset=6 + col]
            + coefficients[unsafe_offset=9 + col]
        )


def _disjoint(a: DeviceBuffer[.float32], b: DeviceBuffer[.float32]) raises:
    if len(a) == 0 or len(b) == 0:
        return
    if max(len(a), len(b)) > 9223372036854775807 // 4:
        raise Error("Device extent overflow")
    var start = UInt(a.unsafe_ptr())
    var target = UInt(b.unsafe_ptr())
    if (target >= start and target - start < UInt(len(a) * 4)) or (
        target < start and start - target < UInt(len(b) * 4)
    ):
        raise Error("Device transform buffers overlap")


def transform_points_into(
    ctx: DeviceContext,
    points: DeviceBuffer[.float32],
    coefficients: DeviceBuffer[.float32],
    output: DeviceBuffer[.float32],
) raises:
    """Enqueue packed XYZ affine transformation with no implicit upload/readback.

    Coefficients are the 12-value layout returned by pack_affine32. All buffers
    belong to the supplied context; callers retain them until queued work ends.
    """
    var target = ctx.copy().into_unknown_target()
    if (
        points.context_unknown() != target
        or coefficients.context_unknown() != target
        or output.context_unknown() != target
    ):
        raise Error("Device buffers must share the transform context")
    if len(coefficients) != 12 or len(points) % 3 or len(output) != len(points):
        raise Error("Device transform extent mismatch")
    _disjoint(points, output)
    _disjoint(coefficients, output)
    var count = len(points) // 3
    if count == 0:
        return
    var blocks = (count - 1) // 128 + 1
    if blocks > 2147483647:
        raise Error("Device transform grid limit exceeded")
    ctx.enqueue_function[_affine_points](
        points,
        coefficients,
        output,
        Int64(count),
        grid_dim=blocks,
        block_dim=128,
    )


def _upload[
    dtype: DType
](ctx: DeviceContext, values: ImmSpan[Scalar[dtype], _]) raises -> DeviceBuffer[
    dtype
]:
    var result = ctx.enqueue_create_buffer[dtype](len(values))
    if len(values):
        ctx.enqueue_copy(dst_buf=result, src=values)
        ctx.synchronize()
    return result^


def _matrix32(values: ImmSpan[Float64, _], output: MutSpan[Float32, _]) raises:
    if len(values) != len(output):
        raise Error("Scene transform extent changed")
    for i in range(len(values)):
        var narrowed = Float32(values[i])
        if not isfinite(narrowed):
            raise Error("Non-finite or out-of-range scene transform")
        output[i] = narrowed


struct DeviceSceneBuffers(Movable):
    """One explicit upload of packed mesh geometry to real MAX buffers.

    Point/topology data retain source layout. USD matrices are narrowed to
    Float32 for portable Metal/CUDA use. Buffers are ready on return.
    """

    var _context: DeviceContext[]
    var _paths: List[String]
    var _host_matrices: List[Float64]
    var _upload_matrices: List[Float32]
    var points: DeviceBuffer[.float32]
    var face_counts: DeviceBuffer[.int32]
    var face_indices: DeviceBuffer[.int32]
    var point_offsets: DeviceBuffer[.int64]
    var face_offsets: DeviceBuffer[.int64]
    var index_offsets: DeviceBuffer[.int64]
    var geometry_indices: DeviceBuffer[.int32]
    var surface_indices: DeviceBuffer[.int32]
    var normals: DeviceBuffer[.float32]
    var uvs: DeviceBuffer[.float32]
    var normal_offsets: DeviceBuffer[.int64]
    var uv_offsets: DeviceBuffer[.int64]
    var transforms: DeviceBuffer[.float32]

    def __init__(out self, ctx: DeviceContext[], batch: MeshBatch) raises:
        self._context = ctx
        self._paths = batch.paths()
        self.points = _upload[.float32](ctx, batch.points())
        self.face_counts = _upload[.int32](ctx, batch.face_counts())
        self.face_indices = _upload[.int32](ctx, batch.face_indices())
        self.point_offsets = _upload[.int64](ctx, batch.point_offsets())
        self.face_offsets = _upload[.int64](ctx, batch.face_offsets())
        self.index_offsets = _upload[.int64](ctx, batch.index_offsets())
        self.geometry_indices = _upload[.int32](ctx, batch.geometry_indices())
        self.surface_indices = _upload[.int32](ctx, batch.surface_indices())
        self.normals = _upload[.float32](ctx, batch.normals())
        self.uvs = _upload[.float32](ctx, batch.uvs())
        self.normal_offsets = _upload[.int64](ctx, batch.normal_offsets())
        self.uv_offsets = _upload[.int64](ctx, batch.uv_offsets())
        self._host_matrices = List[Float64](
            length=len(batch.transforms()), fill=0
        )
        self._upload_matrices = List[Float32](
            length=len(batch.transforms()), fill=0
        )
        _matrix32(batch.transforms(), MutSpan(self._upload_matrices))
        self.transforms = _upload[.float32](ctx, ImmSpan(self._upload_matrices))

    def update_transforms(mut self, batch: MeshBatch) raises:
        """Reuse the matrix allocation for a matching instance-path order.

        Geometry stays unchanged. Rebuild this owner for topology changes.
        """
        var paths = batch.paths()
        if len(paths) != len(self._paths):
            raise Error("Scene instance count changed")
        for i in range(len(paths)):
            if paths[i] != self._paths[i]:
                raise Error("Scene instance order changed")
        _matrix32(batch.transforms(), MutSpan(self._upload_matrices))
        self._upload_transforms()

    def update_transforms_from(
        mut self, stage: Stage, time: TimeCode = .default
    ) raises:
        """Refresh only the known instance transforms, without recapturing meshes.

        Use after transform-only stage edits. Rebuild after topology changes.
        """
        stage.world_transforms_into(
            self._paths, MutSpan(self._host_matrices), time
        )
        _matrix32(ImmSpan(self._host_matrices), MutSpan(self._upload_matrices))
        self._upload_transforms()

    def _upload_transforms(mut self) raises:
        if (
            len(self._upload_matrices) != len(self.transforms)
            or self.transforms.context_unknown()
            != self._context.copy().into_unknown_target()
        ):
            raise Error("Scene transform buffer no longer matches its owner")
        if len(self._upload_matrices):
            self._context.enqueue_copy(
                dst_buf=self.transforms, src=ImmSpan(self._upload_matrices)
            )
            self._context.synchronize()


struct DeviceArticulationBuffers(Movable):
    """Explicit upload of a rooted articulation's typed arrays to MAX."""

    var parents: DeviceBuffer[.int32]
    var parent_joints: DeviceBuffer[.int32]
    var body0: DeviceBuffer[.int32]
    var body1: DeviceBuffer[.int32]
    var axes: DeviceBuffer[.int32]
    var limit_enabled: DeviceBuffer[.int32]
    var drive_enabled: DeviceBuffer[.int32]
    var drive_acceleration: DeviceBuffer[.int32]
    var masses: DeviceBuffer[.float32]
    var densities: DeviceBuffer[.float32]
    var centers_of_mass: DeviceBuffer[.float32]
    var diagonal_inertias: DeviceBuffer[.float32]
    var principal_axes: DeviceBuffer[.float32]
    var positions: DeviceBuffer[.float32]
    var orientations: DeviceBuffer[.float32]
    var joint_positions: DeviceBuffer[.float32]
    var joint_orientations: DeviceBuffer[.float32]
    var limits: DeviceBuffer[.float32]
    var drives: DeviceBuffer[.float32]
    var cone_enabled: DeviceBuffer[.int32]
    var cone_limits: DeviceBuffer[.float32]
    var distance_enabled: DeviceBuffer[.int32]
    var linear_velocities: DeviceBuffer[.float32]
    var angular_velocities: DeviceBuffer[.float32]

    def __init__(
        out self, ctx: DeviceContext, articulation: ArticulationSnapshot
    ) raises:
        self.parents = _upload[.int32](ctx, articulation.parents())
        self.parent_joints = _upload[.int32](ctx, articulation.parent_joints())
        self.body0 = _upload[.int32](ctx, articulation.body0())
        self.body1 = _upload[.int32](ctx, articulation.body1())
        self.axes = _upload[.int32](ctx, articulation.axes())
        self.limit_enabled = _upload[.int32](ctx, articulation.limit_enabled())
        self.drive_enabled = _upload[.int32](ctx, articulation.drive_enabled())
        self.drive_acceleration = _upload[.int32](
            ctx, articulation.drive_acceleration()
        )
        self.masses = _upload[.float32](ctx, articulation.masses())
        self.densities = _upload[.float32](ctx, articulation.densities())
        self.centers_of_mass = _upload[.float32](
            ctx, articulation.centers_of_mass()
        )
        self.diagonal_inertias = _upload[.float32](
            ctx, articulation.diagonal_inertias()
        )
        self.principal_axes = _upload[.float32](
            ctx, articulation.principal_axes()
        )
        self.positions = _upload[.float32](ctx, articulation.positions())
        self.orientations = _upload[.float32](ctx, articulation.orientations())
        self.joint_positions = _upload[.float32](
            ctx, articulation.joint_positions()
        )
        self.joint_orientations = _upload[.float32](
            ctx, articulation.joint_orientations()
        )
        self.limits = _upload[.float32](ctx, articulation.limits())
        self.drives = _upload[.float32](ctx, articulation.drives())
        self.cone_enabled = _upload[.int32](ctx, articulation.cone_enabled())
        self.cone_limits = _upload[.float32](ctx, articulation.cone_limits())
        self.distance_enabled = _upload[.int32](
            ctx, articulation.distance_enabled()
        )
        self.linear_velocities = _upload[.float32](
            ctx, articulation.linear_velocities()
        )
        self.angular_velocities = _upload[.float32](
            ctx, articulation.angular_velocities()
        )
