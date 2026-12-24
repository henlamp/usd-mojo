# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Typed UsdPhysics schema values, retaining stage distance/mass units and degrees.

Mass/density zero and inertia zero retain USD's request for derived values.
Schema readers do not integrate physics or select solver-specific defaults.
They keep authored values; `PhysicsSnapshot` holds what the SDK parser derives.
"""
from std.math import isfinite, sqrt
from std.ffi import c_int, external_call
from ._bridge import _take_strings, _c_bytes, _check, _nonempty_lines
from .errors import UsdError
from .stage import Stage, TimeCode
from .values import Vector3, Quaternion


# The SDK parser treats joint limits beyond this magnitude as unbounded.
comptime _UNBOUNDED = Float64(0.5e38)


@fieldwise_init
struct MassData(ImplicitlyCopyable):
    """Authored mass properties; zero requests a value derived by the solver.

    `has_center_of_mass` is False for the USD fallback of minus infinity.
    """

    var mass: Float64
    var density: Float64
    var center_of_mass: Vector3
    var has_center_of_mass: Bool
    var diagonal_inertia: Vector3
    var principal_axes: Quaternion


@fieldwise_init
struct BodyData(ImplicitlyCopyable):
    """Authored rigid body state in local space.

    Angular velocity is in degrees per second.
    """

    var enabled: Bool
    var kinematic: Bool
    var mass: MassData
    var velocity: Vector3
    var angular_velocity: Vector3


@fieldwise_init
struct MaterialData(Copyable):
    """Bound physics material; without one, `specified` is False and all values are zero.

    Zero is the USD schema fallback, not a solver default.
    """

    var path: String
    var specified: Bool
    var static_friction: Float64
    var dynamic_friction: Float64
    var restitution: Float64
    var density: Float64


@fieldwise_init
struct DriveData(Copyable):
    """Authored drive; `enabled` states whether the drive schema is applied.

    `mode` is `force` or `acceleration`. An infinite maximum force is unlimited.
    """

    var enabled: Bool
    var mode: String
    var stiffness: Float64
    var damping: Float64
    var maximum_force: Float64
    var target_position: Float64
    var target_velocity: Float64


@fieldwise_init
struct JointData(Copyable):
    """Fixed, revolute or prismatic joint in authored USD units.

    `has_limits` follows the SDK parser: a revolute limit needs both bounds, a
    prismatic limit one. Frames keep the authored, unscaled local poses.
    """

    var kind: String
    var enabled: Bool
    var collision_enabled: Bool
    var body0: String
    var body1: String
    var local_position0: Vector3
    var local_rotation0: Quaternion
    var local_position1: Vector3
    var local_rotation1: Quaternion
    var axis: String
    var lower_limit: Float64
    var upper_limit: Float64
    var has_limits: Bool
    var drive: DriveData


def read_mass(
    stage: Stage, var path: String, time: TimeCode = .default
) raises UsdError -> MassData:
    """Read authored mass properties; without `PhysicsMassAPI` all are unset."""
    if not stage.has_schema(path, "PhysicsMassAPI"):
        return MassData(0, 0, .zero, False, .zero, .identity)
    var com = stage.read_vector3(path, "physics:centerOfMass", time)
    var specified = isfinite(com.x) and isfinite(com.y) and isfinite(com.z)
    return MassData(
        stage.read_float(path, "physics:mass", time),
        stage.read_float(path, "physics:density", time),
        com,
        specified,
        stage.read_vector3(path, "physics:diagonalInertia", time),
        stage.read_quaternion(path, "physics:principalAxes", time),
    )


def read_body(
    stage: Stage, var path: String, time: TimeCode = .default
) raises UsdError -> BodyData:
    """Read a rigid body; a prim without `PhysicsRigidBodyAPI` raises."""
    if not stage.has_schema(path, "PhysicsRigidBodyAPI"):
        raise UsdError(.type_mismatch, "Prim has no PhysicsRigidBodyAPI")
    return BodyData(
        stage.read_bool(path, "physics:rigidBodyEnabled", time),
        stage.read_bool(path, "physics:kinematicEnabled", time),
        read_mass(stage, path, time),
        stage.read_vector3(path, "physics:velocity", time),
        stage.read_vector3(path, "physics:angularVelocity", time),
    )


def read_material(
    stage: Stage, var collider_path: String, time: TimeCode = .default
) raises UsdError -> MaterialData:
    """Read the physics material bound to or inherited by a collider.

    The SDK parser ignores the binding if the collider lacks
    `MaterialBindingAPI`.
    """
    var path = stage.physics_material_path(collider_path)
    if path.byte_length() == 0 or not stage.has_schema(
        path, "PhysicsMaterialAPI"
    ):
        return MaterialData(path, False, 0, 0, 0, 0)
    return MaterialData(
        path,
        True,
        stage.read_float(path, "physics:staticFriction", time),
        stage.read_float(path, "physics:dynamicFriction", time),
        stage.read_float(path, "physics:restitution", time),
        stage.read_float(path, "physics:density", time),
    )


def read_drive(
    stage: Stage, var path: String, instance: String, time: TimeCode = .default
) raises UsdError -> DriveData:
    """Read the drive for one axis.

    `instance` is `angular`, `linear`, `transX` to `transZ`, `rotX` to `rotZ` or
    `distance`.
    """
    if not stage.has_schema(path, String("PhysicsDriveAPI:", instance)):
        return DriveData(False, "force", 0, 0, 0, 0, 0)
    var prefix = String("drive:", instance, ":physics:")
    return DriveData(
        True,
        stage.read_text(path, prefix + "type", time),
        stage.read_float(path, prefix + "stiffness", time),
        stage.read_float(path, prefix + "damping", time),
        stage.read_float(path, prefix + "maxForce", time),
        stage.read_float(path, prefix + "targetPosition", time),
        stage.read_float(path, prefix + "targetVelocity", time),
    )


def _endpoint(
    stage: Stage, var path: String, var name: String
) raises UsdError -> String:
    var targets = stage.relationship_targets(path, name)
    if len(targets) > 1:
        raise UsdError(
            .invalid_data, "A USD joint endpoint must have zero or one target"
        )
    return targets[0] if len(targets) else String("")


@fieldwise_init
struct JointFrameData(Copyable):
    """Frames, bodies and break limits that all joint types share.

    An empty body path is the world. Local positions are authored values without
    the body's scale.
    """

    var kind: String
    var enabled: Bool
    var collision_enabled: Bool
    var exclude_from_articulation: Bool
    var body0: String
    var body1: String
    var local_position0: Vector3
    var local_rotation0: Quaternion
    var local_position1: Vector3
    var local_rotation1: Quaternion
    var break_force: Float64
    var break_torque: Float64


def read_joint_frame(
    stage: Stage, path: String, time: TimeCode = .default
) raises UsdError -> JointFrameData:
    """Read common frame and break limits on a physics joint."""
    var name = _c_bytes(path)
    var is_joint = external_call["usdm_is_physics_joint", c_int](
        stage._handle, name.unsafe_ptr()
    )
    _check(Int64(is_joint))
    if not is_joint:
        raise UsdError(.type_mismatch, "Prim is not a PhysicsJoint")
    return _joint_frame(stage, path, time, stage.prim_type(path), True)


def _joint_frame(
    stage: Stage, path: String, time: TimeCode, kind: String, extended: Bool
) raises UsdError -> JointFrameData:
    # Keep the legacy reader independent of break and articulation opinions that
    # it does not expose, including blocked values on those attributes.
    return JointFrameData(
        kind,
        stage.read_bool(path, "physics:jointEnabled", time),
        stage.read_bool(path, "physics:collisionEnabled", time),
        stage.read_bool(
            path, "physics:excludeFromArticulation", time
        ) if extended else False,
        _endpoint(stage, path, "physics:body0"),
        _endpoint(stage, path, "physics:body1"),
        stage.read_vector3(path, "physics:localPos0", time),
        stage.read_quaternion(path, "physics:localRot0", time),
        stage.read_vector3(path, "physics:localPos1", time),
        stage.read_quaternion(path, "physics:localRot1", time),
        stage.read_float(path, "physics:breakForce", time) if extended else 0,
        stage.read_float(path, "physics:breakTorque", time) if extended else 0,
    )


@fieldwise_init
struct SphericalJointData(Copyable):
    """Spherical joint with cone angles in degrees; a negative angle is
    unlimited.
    """

    var frame: JointFrameData
    var axis: String
    var cone_angle0: Float64
    var cone_angle1: Float64


def read_spherical_joint(
    stage: Stage, path: String, time: TimeCode = .default
) raises UsdError -> SphericalJointData:
    """Preserve USD cone angles in degrees, including negative unset limits."""
    if stage.prim_type(path) != "PhysicsSphericalJoint":
        raise UsdError(.type_mismatch, "Prim is not a PhysicsSphericalJoint")
    return SphericalJointData(
        read_joint_frame(stage, path, time),
        stage.read_text(path, "physics:axis", time),
        stage.read_float(path, "physics:coneAngle0Limit", time),
        stage.read_float(path, "physics:coneAngle1Limit", time),
    )


@fieldwise_init
struct DistanceJointData(Copyable):
    """Distance joint limits in stage units; a negative value is unlimited."""

    var frame: JointFrameData
    var minimum: Float64
    var maximum: Float64


def read_distance_joint(
    stage: Stage, path: String, time: TimeCode = .default
) raises UsdError -> DistanceJointData:
    """Preserve USD stage-distance limits and negative unset values."""
    if stage.prim_type(path) != "PhysicsDistanceJoint":
        raise UsdError(.type_mismatch, "Prim is not a PhysicsDistanceJoint")
    return DistanceJointData(
        read_joint_frame(stage, path, time),
        stage.read_float(path, "physics:minDistance", time),
        stage.read_float(path, "physics:maxDistance", time),
    )


@fieldwise_init
struct AxisLimitData(ImplicitlyCopyable):
    """Limit of one D6 axis; `low` above `high` locks the axis."""

    var applied: Bool
    var low: Float64
    var high: Float64


def read_axis_limit(
    stage: Stage, path: String, instance: String, time: TimeCode = .default
) raises UsdError -> AxisLimitData:
    """Read a multiple-apply PhysicsLimitAPI instance without altering sentinels.
    """
    if not stage.has_schema(path, String("PhysicsLimitAPI:", instance)):
        return AxisLimitData(False, 0, 0)
    var prefix = String("limit:", instance, ":physics:")
    return AxisLimitData(
        True,
        stage.read_float(path, prefix + "low", time),
        stage.read_float(path, prefix + "high", time),
    )


def read_joint(
    stage: Stage, var path: String, time: TimeCode = .default
) raises UsdError -> JointData:
    """Read a fixed, revolute or prismatic joint with its drive.

    The other joint types have their own readers.
    """
    var kind = stage.prim_type(path)
    if (
        kind != "PhysicsFixedJoint"
        and kind != "PhysicsRevoluteJoint"
        and kind != "PhysicsPrismaticJoint"
    ):
        raise UsdError(
            .invalid_argument,
            "Typed joint reader supports fixed, revolute and prismatic joints",
        )
    var axis = String("X")
    var lower = Float64(0)
    var upper = Float64(0)
    var limits = False
    var drive = DriveData(False, "force", 0, 0, 0, 0, 0)
    if kind != "PhysicsFixedJoint":
        axis = stage.read_text(path, "physics:axis", time)
        lower = stage.read_float(path, "physics:lowerLimit", time)
        upper = stage.read_float(path, "physics:upperLimit", time)
        # An unbounded side disables a revolute limit but not a prismatic one.
        var has_lower = isfinite(lower) and lower > -_UNBOUNDED
        var has_upper = isfinite(upper) and upper < _UNBOUNDED
        limits = (
            has_lower and has_upper
        ) if kind == "PhysicsRevoluteJoint" else (has_lower or has_upper)
        drive = read_drive(
            stage,
            path,
            "angular" if kind == "PhysicsRevoluteJoint" else "linear",
            time,
        )
    var frame = _joint_frame(stage, path, time, kind, False)
    return JointData(
        kind,
        frame.enabled,
        frame.collision_enabled,
        frame.body0.copy(),
        frame.body1.copy(),
        frame.local_position0,
        frame.local_rotation0,
        frame.local_position1,
        frame.local_rotation1,
        axis,
        lower,
        upper,
        limits,
        drive^,
    )


@fieldwise_init
struct PhysicsSceneData(ImplicitlyCopyable):
    """Gravity direction and magnitude in stage units per second squared."""

    var gravity_direction: Vector3
    var gravity_magnitude: Float64


@fieldwise_init
struct CollisionData(Copyable):
    """Authored collider settings.

    `approximation` is empty without `PhysicsMeshCollisionAPI`.
    """

    var path: String
    var geometry_type: String
    var enabled: Bool
    var approximation: String
    var material: MaterialData


def read_physics_scene(
    stage: Stage, path: String, time: TimeCode = .default
) raises UsdError -> PhysicsSceneData:
    """Return authored/schema-fallback values, including USD gravity sentinels.
    """
    if stage.prim_type(path) != "PhysicsScene":
        raise UsdError(.type_mismatch, "Prim is not a PhysicsScene")
    return PhysicsSceneData(
        stage.read_vector3(path, "physics:gravityDirection", time),
        stage.read_float(path, "physics:gravityMagnitude", time),
    )


def resolve_physics_scene(
    stage: Stage, path: String, time: TimeCode = .default
) raises UsdError -> PhysicsSceneData:
    """Resolve gravity defaults and normalize direction in stage units."""
    var scene = read_physics_scene(stage, path, time)
    var direction = scene.gravity_direction
    if not (
        isfinite(direction.x)
        and isfinite(direction.y)
        and isfinite(direction.z)
    ):
        raise UsdError(.invalid_data, "Gravity direction must be finite")
    var length = sqrt(
        direction.x * direction.x
        + direction.y * direction.y
        + direction.z * direction.z
    )
    if length == 0:
        var axis = stage.up_axis()
        if axis == "Y":
            direction = Vector3(0, -1, 0)
        elif axis == "Z":
            direction = Vector3(0, 0, -1)
        else:
            raise UsdError(.invalid_data, "Invalid USD up axis")
    else:
        direction = Vector3(
            direction.x / length, direction.y / length, direction.z / length
        )
    var magnitude = scene.gravity_magnitude
    if magnitude < 0:
        var meters = stage.meters_per_unit()
        if not isfinite(meters) or meters <= 0:
            raise UsdError(.invalid_data, "Invalid USD metersPerUnit")
        # The SDK parser uses the same value for earth gravity.
        magnitude = 9.81 / meters
    if not isfinite(magnitude):
        raise UsdError(
            .invalid_data, "Gravity magnitude must resolve to a finite value"
        )
    return PhysicsSceneData(direction, magnitude)


def read_collision(
    stage: Stage, path: String, time: TimeCode = .default
) raises UsdError -> CollisionData:
    """Read a collider; a prim without `PhysicsCollisionAPI` raises.

    `material` is the one bound to the collider itself. Face subsets of a mesh
    have their own; pass their paths to `read_material`.
    """
    if not stage.has_schema(path, "PhysicsCollisionAPI"):
        raise UsdError(.type_mismatch, "Prim has no PhysicsCollisionAPI")
    var approximation = String("")
    if stage.has_schema(path, "PhysicsMeshCollisionAPI"):
        approximation = stage.read_text(path, "physics:approximation", time)
    return CollisionData(
        path,
        stage.prim_type(path),
        stage.read_bool(path, "physics:collisionEnabled", time),
        approximation^,
        read_material(stage, path, time),
    )


@fieldwise_init
struct PhysicsInventory(Copyable):
    """Composed working-set paths and unconverted USD stage units."""

    var meters_per_unit: Float64
    var kilograms_per_unit: Float64
    var up_axis: String
    var scenes: List[String]
    var bodies: List[String]
    var colliders: List[String]
    var articulation_roots: List[String]
    var joints: List[String]
    var other_joint_types: List[String]


def physics_inventory(
    stage: Stage, *, include_instance_proxies: Bool = False
) raises UsdError -> PhysicsInventory:
    """Discover active physics objects without expanding inactive payloads.

    Unrecognized joint types remain visible to runtime adapters rather than
    being silently treated as supported joints.
    """
    var groups = _take_strings(
        external_call["usdm_physics_inventory", UInt64](
            stage._handle, c_int(include_instance_proxies)
        )
    )
    if len(groups) != 6:
        raise UsdError(.internal, "Invalid physics inventory")
    return PhysicsInventory(
        stage.meters_per_unit(),
        stage.kilograms_per_unit(),
        stage.up_axis(),
        _nonempty_lines(groups[0]),
        _nonempty_lines(groups[1]),
        _nonempty_lines(groups[2]),
        _nonempty_lines(groups[3]),
        _nonempty_lines(groups[4]),
        _nonempty_lines(groups[5]),
    )
