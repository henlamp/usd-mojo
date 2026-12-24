# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""World poses written back to a stage, live or as a recording."""
from std.collections import ImmSpan
from std.ffi import c_int, external_call
from .stage import Stage, TimeCode, _validate_time
from .errors import UsdError
from ._bridge import _c_bytes, _check, _error, _StringsOwner


def _pose_dtype[dtype: DType]() raises UsdError -> Bool:
    """Whether poses are Float64 rather than Float32."""
    if dtype != DType.float32 and dtype != DType.float64:
        raise UsdError(.unsupported, "Poses must be Float32 or Float64")
    return dtype == DType.float64


struct PoseWriter(Movable, Sized):
    """Write world poses of ordered prims, one call per simulation step.

    A pose is the position and rotation that `PhysicsSnapshot` and
    `ArticulationSnapshot` report for a body. The writer converts it to the local
    transform, also below moving or scaled ancestors and for nested bodies, and
    keeps the scale the prim had when the writer was created.

    It authors its own operations `xformOp:translate:usd_mojo` and
    `xformOp:orient:usd_mojo` and a new `xformOpOrder` in the edit target. The
    earlier operations stay in the file without effect; use another layer as edit
    target to keep their order too. With time codes this
    records an animation whose rotations are interpolated correctly.
    """

    var _handle: UInt64
    var _count: Int

    def __init__(
        out self,
        stage: Stage,
        paths: List[String],
        time: TimeCode = .default,
    ) raises UsdError:
        """Read scales and ancestors at `time`, without editing the stage."""
        self._handle = 0
        self._count = len(paths)
        _validate_time(time)
        var names = _StringsOwner(paths)
        self._handle = external_call["usdm_pose_writer_open", UInt64](
            stage._handle, names.handle, time.value, c_int(time.is_default)
        )
        if not self._handle:
            raise _error()

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self._count = move._count

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_pose_writer_close", NoneType](self._handle)

    def __len__(self) -> Int:
        return self._count

    def write[
        dtype: DType
    ](
        mut self,
        mut stage: Stage,
        positions: ImmSpan[Scalar[dtype], _],
        orientations: ImmSpan[Scalar[dtype], _],
        time: TimeCode = .default,
    ) raises UsdError:
        """Author XYZ and WXYZ per prim in stage units as one change.

        `dtype` is Float32 or Float64. Orientations are normalized. Invalid
        numbers raise before any edit. The first write to an edit target raises
        if a stronger opinion hides the pose. Default poses have no effect at time
        codes if the writer's operations have samples. The first sample also
        authors the unchanged default pose, which `PhysicsSnapshot` reads.
        """
        var wide = _pose_dtype[dtype]()
        _validate_time(time)
        _check(
            Int64(
                external_call["usdm_pose_writer_write", c_int](
                    self._handle,
                    stage._handle,
                    positions.unsafe_ptr(),
                    Int64(len(positions)),
                    orientations.unsafe_ptr(),
                    Int64(len(orientations)),
                    c_int(wide),
                    time.value,
                    c_int(time.is_default),
                )
            )
        )
