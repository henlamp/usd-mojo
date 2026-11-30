# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.collections import Array, ImmSpan
from std.ffi import c_int, external_call
from .physics_snapshot import PhysicsSnapshot
from .errors import UsdError
from ._bridge import (
    _c_bytes,
    _packed_metadata,
    _unsafe_packed_view,
    _take_strings,
)


struct ArticulationSnapshot(Movable):
    """Rooted forest of SDK articulation bodies and joints, retaining USD units.

    Body/joint arrays follow bodies()/joints(). Parents and endpoints use -1
    for roots/world. Axes are X=0, Y=1, Z=2, absent=-1. Quaternion order WXYZ.
    Each joint has seven DOF slots: distance, transXYZ, rotXYZ. Limits are
    lower/upper; drives are target position, velocity, force limit, stiffness,
    damping. Unavailable numeric fields are NaN; enable masks are 0/1.
    Spherical cones and distance min/max masks have dedicated arrays.
    """

    var _handle: UInt64
    var _info: Array[UInt64, 48]

    def __init__(
        out self, physics: PhysicsSnapshot, path: String
    ) raises UsdError:
        self._handle = 0
        var key = _c_bytes(path)
        var handle = external_call["usdm_articulation_open", UInt64](
            physics._handle, key.unsafe_ptr()
        )
        self._info = _packed_metadata[
            48, "usdm_articulation_info", "usdm_articulation_close"
        ](handle)
        self._handle = handle

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self._info = move._info^

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_articulation_close", NoneType](self._handle)

    def _names(self, kind: Int) raises UsdError -> List[String]:
        return _take_strings(
            external_call["usdm_articulation_names", UInt64](
                self._handle, c_int(kind)
            )
        )

    def bodies(self) raises UsdError -> List[String]:
        return self._names(0)

    def joints(self) raises UsdError -> List[String]:
        return self._names(1)

    def joint_kinds(self) raises UsdError -> List[String]:
        return self._names(2)

    def _view[
        dtype: DType
    ](self, index: Int) -> ImmSpan[Scalar[dtype], origin_of(self)]:
        return _unsafe_packed_view[dtype, 48, origin_of(self)](
            self._info, index
        )

    def parents(self) -> ImmSpan[Int32, origin_of(self)]:
        return self._view[.int32](0)

    def parent_joints(self) -> ImmSpan[Int32, origin_of(self)]:
        return self._view[.int32](1)

    def body0(self) -> ImmSpan[Int32, origin_of(self)]:
        return self._view[.int32](2)

    def body1(self) -> ImmSpan[Int32, origin_of(self)]:
        return self._view[.int32](3)

    def axes(self) -> ImmSpan[Int32, origin_of(self)]:
        return self._view[.int32](4)

    def limit_enabled(self) -> ImmSpan[Int32, origin_of(self)]:
        return self._view[.int32](5)

    def drive_enabled(self) -> ImmSpan[Int32, origin_of(self)]:
        return self._view[.int32](6)

    def drive_acceleration(self) -> ImmSpan[Int32, origin_of(self)]:
        return self._view[.int32](7)

    def masses(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](8)

    def densities(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](9)

    def centers_of_mass(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](10)

    def diagonal_inertias(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](11)

    def principal_axes(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](12)

    def positions(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](13)

    def orientations(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](14)

    def joint_positions(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](15)

    def joint_orientations(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](16)

    def limits(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](17)

    def drives(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](18)

    def cone_enabled(self) -> ImmSpan[Int32, origin_of(self)]:
        return self._view[.int32](19)

    def cone_limits(self) -> ImmSpan[Float32, origin_of(self)]:
        """Two cone angle limits per joint, NaN for other joint kinds."""
        return self._view[.float32](20)

    def distance_enabled(self) -> ImmSpan[Int32, origin_of(self)]:
        """Two masks per joint: distance minimum and maximum enabled."""
        return self._view[.int32](21)

    def linear_velocities(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](22)

    def angular_velocities(self) -> ImmSpan[Float32, origin_of(self)]:
        return self._view[.float32](23)
