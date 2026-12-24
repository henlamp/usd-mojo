# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Physics of point instancers, which the SDK parser skips."""
from std.collections import Array, ImmSpan
from std.ffi import c_int, external_call
from .physics_snapshot import PhysicsSnapshot
from .poses import _pose_dtype
from .stage import Stage, TimeCode, _validate_time
from .errors import UsdError
from ._bridge import (
    _c_bytes,
    _check,
    _packed_metadata,
    _take_strings,
    _unsafe_packed_view,
)


struct InstancedPhysics(Movable, Sized):
    """Rigid bodies and static shapes of every active instance in the world.

    `physics` holds the parsed prototypes, including their joints, articulations
    and materials. A row is one body, or one shape without a body, of one
    instance: `descriptors` names its entry in `physics`. A shape that belongs to
    a body of its prototype has no row, and joints apply within an instance.

    `inactiveIds` and `invisibleIds` remove instances. Physics in an instancer
    inside a prototype raises `unsupported`.
    """

    var physics: PhysicsSnapshot
    var _handle: UInt64
    var _info: Array[UInt64, 20]

    def __init__(
        out self,
        stage: Stage,
        path: String,
        time: TimeCode = .default,
        *,
        check_issues: Bool = False,
    ) raises UsdError:
        self._handle = 0
        _validate_time(time)
        var p = _c_bytes(path)
        var prototypes = _take_strings(
            external_call["usdm_instancer_prototypes", UInt64](
                stage._handle, p.unsafe_ptr()
            )
        )
        if len(prototypes) == 0:
            raise UsdError(.invalid_data, "PointInstancer has no prototypes")
        self.physics = PhysicsSnapshot(
            stage, prototypes, List[String](), check_issues=check_issues
        )
        var handle = external_call["usdm_instanced_open", UInt64](
            stage._handle,
            p.unsafe_ptr(),
            self.physics._handle,
            time.value,
            c_int(time.is_default),
        )
        self._info = _packed_metadata[
            20, "usdm_instanced_info", "usdm_instanced_close"
        ](handle)
        self._handle = handle

    def __init__(out self, *, deinit move: Self):
        self.physics = move.physics^
        self._handle = move._handle
        self._info = move._info^

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_instanced_close", NoneType](self._handle)

    def __len__(self) -> Int:
        return Int(self._info[1])

    def _view[
        dtype: DType
    ](self, index: Int) -> ImmSpan[Scalar[dtype], origin_of(self)]:
        return _unsafe_packed_view[dtype, 20, origin_of(self)](
            self._info, index
        )

    def descriptors(self) -> ImmSpan[Int32, origin_of(self)]:
        """Index per row into `physics.descriptors()`."""
        return self._view[.int32](0)

    def instances(self) -> ImmSpan[Int32, origin_of(self)]:
        """Instance index per row, as in `protoIndices`."""
        return self._view[.int32](1)

    def is_body(self) -> ImmSpan[Int32, origin_of(self)]:
        """1 per row for a rigid body, 0 for a shape without a body."""
        return self._view[.int32](2)

    def ids(self) -> ImmSpan[Int64, origin_of(self)]:
        """Authored `ids` entry per row, or the instance index without `ids`."""
        return self._view[.int64](3)

    def transforms(self) -> ImmSpan[Float64, origin_of(self)]:
        """Packed USD row-vector world transform per row."""
        return self._view[.float64](4)

    def positions(self) -> ImmSpan[Float64, origin_of(self)]:
        """World position XYZ per row in stage units."""
        return self._view[.float64](5)

    def orientations(self) -> ImmSpan[Float64, origin_of(self)]:
        """World orientation WXYZ per row."""
        return self._view[.float64](6)

    def scales(self) -> ImmSpan[Float64, origin_of(self)]:
        """World scale XYZ per row, including the scale of the instance.

        The descriptor's `scale` and shape offsets describe the prototype. Divide
        by that scale to get the additional factor of the instance.
        """
        return self._view[.float64](7)

    def linear_velocities(self) -> ImmSpan[Float32, origin_of(self)]:
        """World velocity XYZ per row from the instancer, or NaN.

        Includes the part that the angular velocity causes at the body's position.
        """
        return self._view[.float32](8)

    def angular_velocities(self) -> ImmSpan[Float32, origin_of(self)]:
        """World angular velocity XYZ per row in degrees per second, or NaN."""
        return self._view[.float32](9)

    def write[
        dtype: DType
    ](
        mut self,
        mut stage: Stage,
        positions: ImmSpan[Scalar[dtype], _],
        orientations: ImmSpan[Scalar[dtype], _],
        time: TimeCode = .default,
    ) raises UsdError:
        """Author new world poses, XYZ and WXYZ per row, into the instancer.

        Rows of static shapes are ignored and instances without a row keep their
        pose. Orientations go to `orientationsf`, which USD prefers over the half
        precision `orientations`; existing values are copied there. An instance stores one pose, so a prototype
        with several bodies raises `unsupported`. Authored velocities and
        accelerations are blocked at `time`, since USD would apply them to the new
        poses. The views keep the captured
        state.
        """
        var wide = _pose_dtype[dtype]()
        _validate_time(time)
        _check(
            Int64(
                external_call["usdm_instanced_write", c_int](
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
