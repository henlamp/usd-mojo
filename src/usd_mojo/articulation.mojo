# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Rooted articulation arrays from a parsed physics snapshot."""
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

    Static colliders and disabled bodies count as the world. A joint with
    `physics:excludeFromArticulation`, which closes a loop, is listed but is no
    parent joint; its endpoint is -2 for a body outside the articulation.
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
        """Rigid body paths; their order defines the body index."""
        return self._names(0)

    def joints(self) raises UsdError -> List[String]:
        """Joint paths; their order defines the joint index."""
        return self._names(1)

    def joint_kinds(self) raises UsdError -> List[String]:
        """Parser kind per joint, for example `RevoluteJoint` or `D6Joint`."""
        return self._names(2)

    def _view[
        dtype: DType
    ](self, index: Int) -> ImmSpan[Scalar[dtype], origin_of(self)]:
        return _unsafe_packed_view[dtype, 48, origin_of(self)](
            self._info, index
        )

    def parents(self) -> ImmSpan[Int32, origin_of(self)]:
        """Parent body index per body, or -1 for a root."""
        return self._view[.int32](0)

    def parent_joints(self) -> ImmSpan[Int32, origin_of(self)]:
        """Joint index that leads to each body, or -1 for a floating root."""
        return self._view[.int32](1)

    def body0(self) -> ImmSpan[Int32, origin_of(self)]:
        """First body index per joint, -1 for the world, or -2 for an external
        body on an excluded joint.
        """
        return self._view[.int32](2)

    def body1(self) -> ImmSpan[Int32, origin_of(self)]:
        """Second body index per joint, -1 for the world, or -2 for an external
        body on an excluded joint.
        """
        return self._view[.int32](3)

    def axes(self) -> ImmSpan[Int32, origin_of(self)]:
        """Axis per joint: 0, 1 or 2 for X, Y or Z, or -1 without one axis."""
        return self._view[.int32](4)

    def limit_enabled(self) -> ImmSpan[Int32, origin_of(self)]:
        """Seven 0/1 masks per joint in DOF order."""
        return self._view[.int32](5)

    def drive_enabled(self) -> ImmSpan[Int32, origin_of(self)]:
        """Seven 0/1 masks per joint in DOF order."""
        return self._view[.int32](6)

    def drive_acceleration(self) -> ImmSpan[Int32, origin_of(self)]:
        """Seven 0/1 masks per joint: 1 for an acceleration drive, 0 for force.
        """
        return self._view[.int32](7)

    def masses(self) -> ImmSpan[Float32, origin_of(self)]:
        """Authored mass per body in stage mass units; 0 requests a derived
        mass.

        This and the other mass fields are NaN without `PhysicsMassAPI`.
        """
        return self._view[.float32](8)

    def densities(self) -> ImmSpan[Float32, origin_of(self)]:
        """Authored density per body in stage units; 0 if unauthored."""
        return self._view[.float32](9)

    def centers_of_mass(self) -> ImmSpan[Float32, origin_of(self)]:
        """XYZ per body in its local frame.

        The USD fallback of minus infinity requests a derived center.
        """
        return self._view[.float32](10)

    def diagonal_inertias(self) -> ImmSpan[Float32, origin_of(self)]:
        """XYZ per body along the principal axes; 0 if unauthored."""
        return self._view[.float32](11)

    def principal_axes(self) -> ImmSpan[Float32, origin_of(self)]:
        """Quaternion WXYZ per body; all zero if unauthored."""
        return self._view[.float32](12)

    def positions(self) -> ImmSpan[Float32, origin_of(self)]:
        """World position XYZ per body in stage units."""
        return self._view[.float32](13)

    def orientations(self) -> ImmSpan[Float32, origin_of(self)]:
        """World orientation WXYZ per body."""
        return self._view[.float32](14)

    def joint_positions(self) -> ImmSpan[Float32, origin_of(self)]:
        """Local XYZ for body 0, then body 1, per joint.

        The parser scales them by the body and moves them to the rigid body if
        the joint targets a descendant of it.
        """
        return self._view[.float32](15)

    def joint_orientations(self) -> ImmSpan[Float32, origin_of(self)]:
        """Local WXYZ for body 0, then body 1, per joint."""
        return self._view[.float32](16)

    def limits(self) -> ImmSpan[Float32, origin_of(self)]:
        """Lower and upper limit for each of the seven DOF slots per joint.

        Angles are in degrees and distances in stage units.
        """
        return self._view[.float32](17)

    def drives(self) -> ImmSpan[Float32, origin_of(self)]:
        """Five drive values for each of the seven DOF slots per joint.

        The order is target position, target velocity, force limit, stiffness
        and damping.
        """
        return self._view[.float32](18)

    def cone_enabled(self) -> ImmSpan[Int32, origin_of(self)]:
        """One 0/1 mask per joint for spherical cone limits."""
        return self._view[.int32](19)

    def cone_limits(self) -> ImmSpan[Float32, origin_of(self)]:
        """Two cone angle limits per joint, NaN for other joint kinds."""
        return self._view[.float32](20)

    def distance_enabled(self) -> ImmSpan[Int32, origin_of(self)]:
        """Two masks per joint: distance minimum and maximum enabled."""
        return self._view[.int32](21)

    def linear_velocities(self) -> ImmSpan[Float32, origin_of(self)]:
        """Initial XYZ velocity per body in stage units per second."""
        return self._view[.float32](22)

    def angular_velocities(self) -> ImmSpan[Float32, origin_of(self)]:
        """Initial XYZ angular velocity per body in degrees per second."""
        return self._view[.float32](23)
