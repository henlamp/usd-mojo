# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Typed schema readers and the parsed snapshot must describe the same physics.

The snapshot itself is compared with the SDK in tools/physics_snapshot_check.py.
"""
from std.collections import ImmSpan
from std.math import isfinite, sqrt
from std.sys import argv
from std.testing import assert_equal, assert_true
from usd_mojo import (
    ArticulationSnapshot,
    JointFrameData,
    PhysicsSnapshot,
    Quaternion,
    Stage,
    UsdErrorKind,
    Vector3,
    read_axis_limit,
    MaterialData,
    RuntimeSceneCache,
    read_body,
    read_collision,
    read_distance_joint,
    read_drive,
    read_joint,
    read_joint_frame,
    read_material,
    read_spherical_joint,
    resolve_physics_scene,
)


struct Parsed(Movable):
    """Field access to one descriptor with the path in every failure."""

    var snapshot: PhysicsSnapshot
    var index: Int
    var path: String
    var compared: Int
    var articulations: Int

    def __init__(out self, var snapshot: PhysicsSnapshot):
        self.snapshot = snapshot^
        self.index = 0
        self.path = String("")
        self.compared = 0
        self.articulations = 0

    def number(self, name: String, component: Int = 0) raises -> Float64:
        return self.snapshot.value(self.index, name).numbers[component]

    def expect(
        mut self, name: String, value: Float64, component: Int = 0
    ) raises:
        var wanted = self.number(name, component)
        self.compared += 1
        if wanted != value and not (
            isfinite(wanted)
            and abs(wanted - value) <= 1e-6 * max(Float64(1), abs(wanted))
        ):
            raise Error(
                String(self.path, " ", name, ": ", value, " != ", wanted)
            )

    def expect(mut self, name: String, value: Bool) raises:
        self.compared += 1
        var wanted = self.snapshot.value(self.index, name).unsigned_integers[0]
        if (wanted == 1) != value:
            raise Error(String(self.path, " ", name, " differs"))

    def expect(mut self, name: String, value: Vector3) raises:
        self.expect(name, value.x, 0)
        self.expect(name, value.y, 1)
        self.expect(name, value.z, 2)

    def expect(mut self, name: String, value: Quaternion) raises:
        self.expect(name, value.w, 0)
        self.expect(name, value.x, 1)
        self.expect(name, value.y, 2)
        self.expect(name, value.z, 3)

    def expect_axis(mut self, axis: String) raises:
        self.compared += 1
        var index = self.snapshot.value(self.index, "axis").integers[0]
        assert_equal(axis, ["X", "Y", "Z"][Int(index)], self.path)


def has_issue(codes: List[String], path: String, code: String) -> Bool:
    return String(path, " ", code) in codes


def normalized(q: Quaternion) -> Quaternion:
    var length = sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z)
    if length < 1e-10:
        return .identity
    return Quaternion(q.w / length, q.x / length, q.y / length, q.z / length)


def check_side(
    stage: Stage,
    mut parsed: Parsed,
    side: String,
    target: String,
    position: Vector3,
    rotation: Quaternion,
) raises:
    var links = parsed.snapshot.links(parsed.index, "body" + side)
    var relations = parsed.snapshot.links(parsed.index, "rel" + side)
    if len(links) != len(relations) or (
        len(links) and links[0] != relations[0]
    ):
        return  # The parser moved the frame from the target to its body.
    var scale = Vector3(1, 1, 1)
    if len(links):
        assert_equal(target, links[0], parsed.path)
        scale = stage.transform(target).scale
    parsed.expect(
        "position" + side,
        Vector3(
            position.x * scale.x, position.y * scale.y, position.z * scale.z
        ),
    )
    parsed.expect("orientation" + side, normalized(rotation))


def check_frame(stage: Stage, mut parsed: Parsed, frame: JointFrameData) raises:
    parsed.expect("enabled", frame.enabled)
    parsed.expect("collisionEnabled", frame.collision_enabled)
    parsed.expect("excludeFromArticulation", frame.exclude_from_articulation)
    parsed.expect("breakForce", frame.break_force)
    parsed.expect("breakTorque", frame.break_torque)
    check_side(
        stage,
        parsed,
        "0",
        frame.body0,
        frame.local_position0,
        frame.local_rotation0,
    )
    check_side(
        stage,
        parsed,
        "1",
        frame.body1,
        frame.local_position1,
        frame.local_rotation1,
    )


def check_drive(
    stage: Stage, mut parsed: Parsed, prefix: String, instance: String
) raises:
    var drive = read_drive(stage, parsed.path, instance)
    parsed.expect(prefix + "enabled", drive.enabled)
    if drive.enabled:
        parsed.expect(prefix + "acceleration", drive.mode == "acceleration")
        parsed.expect(prefix + "stiffness", drive.stiffness)
        parsed.expect(prefix + "damping", drive.damping)
        parsed.expect(prefix + "forceLimit", drive.maximum_force)
        parsed.expect(prefix + "targetPosition", drive.target_position)
        parsed.expect(prefix + "targetVelocity", drive.target_velocity)


def check_joint(
    stage: Stage, mut parsed: Parsed, kind: String, codes: List[String]
) raises:
    var path = parsed.path.copy()
    if has_issue(codes, path, "multiple_joint_targets"):
        # The typed reader refuses what the parser silently shortens.
        var rejected = False
        try:
            _ = read_joint_frame(stage, path)
        except e:
            rejected = True
            assert_equal(e.kind, UsdErrorKind.invalid_data)
        assert_true(rejected)
        return
    check_frame(stage, parsed, read_joint_frame(stage, path))
    if kind == "SphericalJoint":
        var ball = read_spherical_joint(stage, path)
        parsed.expect_axis(ball.axis)
        parsed.expect("limit.lower", ball.cone_angle0)
        parsed.expect("limit.upper", ball.cone_angle1)
    elif kind == "DistanceJoint":
        var rope = read_distance_joint(stage, path)
        parsed.expect("limit.lower", rope.minimum)
        parsed.expect("limit.upper", rope.maximum)
        parsed.expect("minEnabled", rope.minimum >= 0)
        parsed.expect("maxEnabled", rope.maximum >= 0)
    elif kind == "D6Joint":
        var fields = parsed.snapshot.field_names(parsed.index)
        for name in fields:
            if name.endswith(".limit.enabled"):
                var instance = String(name.split(".")[0])
                var limit = read_axis_limit(stage, path, instance)
                assert_true(limit.applied)
                parsed.expect(instance + ".limit.lower", limit.low)
                parsed.expect(instance + ".limit.upper", limit.high)
            elif name.endswith(".drive.enabled"):
                var instance = String(name.split(".")[0])
                check_drive(stage, parsed, instance + ".drive.", instance)
    elif kind in ["FixedJoint", "RevoluteJoint", "PrismaticJoint"]:
        var joint = read_joint(stage, path)
        var frame = read_joint_frame(stage, path)
        parsed.expect("enabled", joint.enabled)
        parsed.expect("collisionEnabled", joint.collision_enabled)
        assert_equal(joint.local_position0, frame.local_position0)
        assert_equal(joint.local_position1, frame.local_position1)
        assert_equal(joint.local_rotation0, frame.local_rotation0)
        assert_equal(joint.local_rotation1, frame.local_rotation1)
        if kind != "FixedJoint":
            if not has_issue(codes, path, "unknown_axis"):
                parsed.expect_axis(joint.axis)
            parsed.expect("limit.enabled", joint.has_limits)
            parsed.expect("limit.lower", joint.lower_limit)
            parsed.expect("limit.upper", joint.upper_limit)
            check_drive(
                stage,
                parsed,
                "drive.",
                "angular" if kind == "RevoluteJoint" else "linear",
            )


def check_shape(
    stage: Stage,
    mut parsed: Parsed,
    codes: List[String],
    parts: List[String],
) raises:
    var collision = read_collision(stage, parsed.path)
    parsed.expect("enabled", collision.enabled)
    var material = collision.material.copy()
    var links = parsed.snapshot.links(parsed.index, "materials")
    if has_issue(codes, parsed.path, "ignored_material"):
        assert_true(material.specified and len(links) == 0)
        return
    # The parser lists the materials of face subsets before the collider's own.
    var subsets = 0
    for path in parts:
        if path.startswith(parsed.path + "/"):
            var part = read_material(stage, path)
            # A subset can have a visual material only.
            if part.specified:
                assert_equal(part.path, links[subsets])
                subsets += 1
    # Without the binding API the collider's own is skipped. That is no issue if
    # a subset has the same one.
    var own = material.specified and stage.has_schema(
        parsed.path, "MaterialBindingAPI"
    )
    assert_equal(Int(own), len(links) - subsets, parsed.path)
    if own:
        assert_equal(material.path, links[subsets])
    elif material.specified:
        assert_true(material.path in links, parsed.path)
    else:
        # No invented friction: a missing material has the schema's zeros.
        assert_equal(material.static_friction, 0)
        assert_equal(material.dynamic_friction, 0)
        assert_equal(material.restitution, 0)
        assert_equal(material.density, 0)


def check_body(stage: Stage, mut parsed: Parsed) raises:
    var body = read_body(stage, parsed.path)
    parsed.expect("enabled", body.enabled)
    parsed.expect("kinematic", body.kinematic)
    parsed.expect("linearVelocity", body.velocity)
    parsed.expect("angularVelocity", body.angular_velocity)
    if parsed.snapshot.value(parsed.index, "hasMassAPI").unsigned_integers[0]:
        parsed.expect("mass", body.mass.mass)
        parsed.expect("density", body.mass.density)
        parsed.expect("diagonalInertia", body.mass.diagonal_inertia)
        parsed.expect("principalAxes", body.mass.principal_axes)
        assert_equal(
            body.mass.has_center_of_mass,
            isfinite(parsed.number("centerOfMass")),
        )
        parsed.expect("centerOfMass", body.mass.center_of_mass)


def check_material(
    stage: Stage, mut parsed: Parsed, bound: List[MaterialData]
) raises:
    # Materials are readable through every collider that binds them.
    parsed.expect(
        "staticFriction",
        stage.read_float(parsed.path, "physics:staticFriction"),
    )
    for material in bound:
        if material.path == parsed.path:
            parsed.expect("staticFriction", material.static_friction)
            parsed.expect("dynamicFriction", material.dynamic_friction)
            parsed.expect("restitution", material.restitution)
            parsed.expect("density", material.density)


def expect_row(
    snapshot: PhysicsSnapshot,
    index: Int,
    field: String,
    values: ImmSpan[Float32, _],
    row: Int,
    width: Int,
) raises -> Int:
    """Compare one packed row with a parsed field; absent fields must be NaN."""
    var present = field in snapshot.field_names(index)
    for i in range(width):
        var actual = Float64(values[row * width + i])
        if present:
            assert_equal(actual, snapshot.value(index, field).numbers[i], field)
        else:
            assert_true(actual != actual, field)
    return width


def flag(snapshot: PhysicsSnapshot, index: Int, field: String) raises -> Int32:
    if field not in snapshot.field_names(index):
        return 0
    return Int32(snapshot.value(index, field).unsigned_integers[0])


def dof_prefix(kind: String, axis: Int32, dof: Int) -> String:
    """Field prefix of one of the seven packed joint axes."""
    var names: List[String] = [
        "distance", "transX", "transY", "transZ", "rotX", "rotY", "rotZ"
    ]
    if kind == "D6Joint":
        return names[dof] + "."
    if (
        (kind == "RevoluteJoint" and dof == 4 + Int(axis))
        or (kind == "PrismaticJoint" and dof == 1 + Int(axis))
        or (kind == "DistanceJoint" and dof == 0)
    ):
        return ""
    return "absent."


def check_articulation(
    snapshot: PhysicsSnapshot, path: String
) raises -> Int:
    """Every packed articulation array must repeat the parsed descriptors."""
    var indices = Dict[String, Int]()
    var descriptors = snapshot.descriptors()
    for i in range(len(descriptors)):
        ref item = descriptors[i]
        if item.kind == "RigidBody" or item.kind.endswith("Joint"):
            indices[item.path] = i
    var art = ArticulationSnapshot(snapshot, path)
    var bodies = art.bodies()
    var joints = art.joints()
    var kinds = art.joint_kinds()
    var n = 0
    for i in range(len(bodies)):
        var at = indices[bodies[i]]
        n += expect_row(snapshot, at, "mass", art.masses(), i, 1)
        n += expect_row(snapshot, at, "density", art.densities(), i, 1)
        n += expect_row(
            snapshot, at, "centerOfMass", art.centers_of_mass(), i, 3
        )
        n += expect_row(
            snapshot, at, "diagonalInertia", art.diagonal_inertias(), i, 3
        )
        n += expect_row(
            snapshot, at, "principalAxes", art.principal_axes(), i, 4
        )
        n += expect_row(snapshot, at, "position", art.positions(), i, 3)
        n += expect_row(snapshot, at, "orientation", art.orientations(), i, 4)
        n += expect_row(
            snapshot, at, "linearVelocity", art.linear_velocities(), i, 3
        )
        n += expect_row(
            snapshot, at, "angularVelocity", art.angular_velocities(), i, 3
        )
    var drive_fields: List[String] = [
        "targetPosition",
        "targetVelocity",
        "forceLimit",
        "stiffness",
        "damping",
    ]
    for i in range(len(joints)):
        var at = indices[joints[i]]
        assert_equal(descriptors[at].kind, kinds[i])
        for side in range(2):
            n += expect_row(
                snapshot,
                at,
                String("position", side),
                art.joint_positions(),
                2 * i + side,
                3,
            )
            n += expect_row(
                snapshot,
                at,
                String("orientation", side),
                art.joint_orientations(),
                2 * i + side,
                4,
            )
        assert_equal(
            art.distance_enabled()[2 * i], flag(snapshot, at, "minEnabled")
        )
        assert_equal(
            art.distance_enabled()[2 * i + 1], flag(snapshot, at, "maxEnabled")
        )
        for dof in range(7):
            var slot = 7 * i + dof
            var prefix = dof_prefix(kinds[i], art.axes()[i], dof)
            assert_equal(
                art.limit_enabled()[slot],
                flag(snapshot, at, prefix + "limit.enabled"),
            )
            assert_equal(
                art.drive_enabled()[slot],
                flag(snapshot, at, prefix + "drive.enabled"),
            )
            assert_equal(
                art.drive_acceleration()[slot],
                flag(snapshot, at, prefix + "drive.acceleration"),
            )
            n += expect_row(
                snapshot, at, prefix + "limit.lower", art.limits(), 2 * slot, 1
            )
            n += expect_row(
                snapshot,
                at,
                prefix + "limit.upper",
                art.limits(),
                2 * slot + 1,
                1,
            )
            for f in range(5):
                n += expect_row(
                    snapshot,
                    at,
                    prefix + "drive." + drive_fields[f],
                    art.drives(),
                    5 * slot + f,
                    1,
                )
    return n


def is_tree(snapshot: PhysicsSnapshot, path: String) raises -> Bool:
    try:
        _ = ArticulationSnapshot(snapshot, path)
        return True
    except e:
        assert_equal(e.kind, UsdErrorKind.invalid_data)
        return False


def expect_tree(
    snapshot: PhysicsSnapshot,
    path: String,
    bodies: List[String],
    parents: List[Int],
    parent_joints: List[String],
    root: String = "",
) raises:
    """Compare a tree by names; the SDK does not promise an order."""
    var art = ArticulationSnapshot(snapshot, path + root)
    var names = art.bodies()
    var joints = art.joints()
    assert_equal(len(names), len(bodies), path)
    for i in range(len(bodies)):
        var at = -1
        for k in range(len(names)):
            if names[k] == path + "/" + bodies[i]:
                at = k
        assert_true(at >= 0, bodies[i])
        var parent = Int(art.parents()[at])
        if parents[i] < 0:
            assert_equal(parent, -1, bodies[i])
        else:
            assert_equal(names[parent], path + "/" + bodies[parents[i]])
        var joint = Int(art.parent_joints()[at])
        if parent_joints[i].byte_length():
            assert_equal(joints[joint], path + "/" + parent_joints[i])
        else:
            assert_equal(joint, -1, path)


def check_trees(filename: String) raises:
    """Shapes of articulation that the SDK accepts next to a plain chain."""
    var stage = Stage(filename)
    var snapshot = PhysicsSnapshot(stage)
    expect_tree(snapshot, "/Loop", ["A", "B", "C"], [-1, 0, 1], ["", "AB", "BC"])
    expect_tree(snapshot, "/Floating", ["A", "B"], [-1, 0], ["", "AB"], "/A")
    expect_tree(snapshot, "/Ground", ["A", "B"], [-1, 0], ["Weld", "AB"])
    expect_tree(snapshot, "/Disabled", ["B", "C"], [-1, 0], ["AB", "BC"])
    expect_tree(snapshot, "/Pendulum", ["A"], [-1], ["Hinge"])
    # A nested root repeats nothing, and a missing one is an error.
    var nested = PhysicsSnapshot(stage, ["/Loop/A", "/Loop"], List[String]())
    var single = PhysicsSnapshot(stage, ["/Loop"], List[String]())
    assert_equal(len(nested.descriptors()), len(single.descriptors()))
    var rejected = False
    try:
        _ = PhysicsSnapshot(stage, ["/Missing"], List[String]())
    except e:
        rejected = True
        assert_equal(e.kind, UsdErrorKind.not_found)
    assert_true(rejected)


def check_file(filename: String, mut articulations: Int) raises -> Int:
    var stage = Stage(filename)
    var snapshot = PhysicsSnapshot(stage, check_issues=True)
    var codes = List[String]()
    for issue in snapshot.issues():
        codes.append(String(issue.path, " ", issue.code))
    # Collected once, because scenes can have many thousand prims: materials seen
    # through colliders, and subsets with a material of their own. The parser
    # expands instances, `prim_paths` does not.
    var bound = List[MaterialData]()
    var parts = List[String]()
    var cache = RuntimeSceneCache(stage, include_instance_proxies=True)
    for path in cache.paths():
        if stage.has_schema(path, "PhysicsCollisionAPI"):
            bound.append(read_material(stage, path))
        if stage.prim_type(path) == "GeomSubset" and stage.has_schema(
            path, "MaterialBindingAPI"
        ):
            parts.append(path)
    var descriptors = snapshot.descriptors()
    var parsed = Parsed(snapshot^)
    for i in range(len(descriptors)):
        ref item = descriptors[i]
        if not item.valid:
            continue
        parsed.index = i
        parsed.path = item.path.copy()
        if item.kind.endswith("Joint"):
            check_joint(stage, parsed, item.kind, codes)
        elif item.kind.endswith("Shape"):
            check_shape(stage, parsed, codes, parts)
        elif item.kind == "Articulation":
            # Broken fixtures and a lone link on the world form no rooted tree.
            if is_tree(parsed.snapshot, item.path):
                parsed.articulations += 1
                parsed.compared += check_articulation(
                    parsed.snapshot, item.path
                )
        elif item.kind == "RigidBody":
            check_body(stage, parsed)
        elif item.kind == "RigidBodyMaterial":
            check_material(stage, parsed, bound)
        elif item.kind == "Scene":
            var scene = resolve_physics_scene(stage, item.path)
            parsed.expect("gravityDirection", scene.gravity_direction)
            if not has_issue(codes, item.path, "negative_gravity"):
                parsed.expect("gravityMagnitude", scene.gravity_magnitude)
            else:
                assert_equal(scene.gravity_magnitude, 981)
    articulations += parsed.articulations
    return parsed.compared


def main() raises:
    var compared = 0
    var articulations = 0
    for i in range(1, len(argv())):
        var filename = String(argv()[i])
        compared += check_file(filename, articulations)
        if filename.endswith("articulations.usda"):
            check_trees(filename)
    assert_equal(articulations, 11)
    assert_true(compared > 1000)
    print("PASS typed physics readers agree with the snapshot:", compared)
