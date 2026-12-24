# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Author a two-joint gripper arm with physics, save it and read it back."""
from std.sys import argv
from usd_mojo import (
    ArticulationSnapshot,
    AttributeEdit,
    LocalMatrixEdit,
    Metadata,
    PhysicsSnapshot,
    Stage,
    TimeCode,
    Value,
    create_attribute,
    read_joint,
    set_local_matrices,
    set_metadata,
    set_relationship_targets,
    set_values,
)


def token(value: String) raises -> Value:
    return Value.text("token", [value])


def place(mut stage: Stage, path: String, z: Float64) raises:
    var matrix: List[Float64] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, z, 1]
    set_local_matrices(stage, [LocalMatrixEdit(path, matrix^, .default)])


def add_link(
    mut stage: Stage, path: String, z: Float64, length: Float64, mass: Float64
) raises:
    """Author a rigid body with mass properties and a capsule collider."""
    stage.define_prim(path, "Xform")
    place(stage, path, z)
    stage.apply_schema(path, "PhysicsRigidBodyAPI")
    stage.apply_schema(path, "PhysicsMassAPI")
    stage.set_float(path, "physics:mass", mass)
    stage.set_value(
        path,
        "physics:centerOfMass",
        Value.floating("point3f", [0, 0, length / 2]),
    )
    stage.set_value(
        path,
        "physics:diagonalInertia",
        Value.floating("float3", [mass / 10, mass / 10, mass / 50]),
    )
    var shape = path + "/Collider"
    stage.define_prim(shape, "Capsule")
    place(stage, shape, length / 2)
    stage.set_float(shape, "radius", 0.05)
    stage.set_float(shape, "height", length)
    stage.apply_schema(shape, "PhysicsCollisionAPI")
    stage.apply_schema(shape, "MaterialBindingAPI")
    # An explicit list; an added target would join those of weaker layers.
    set_relationship_targets(
        stage, shape, "material:binding:physics", ["/Robot/Grip"]
    )


def add_joint(
    mut stage: Stage, path: String, kind: String, bodies: List[String], z: Float64
) raises:
    """Connect the origin of the second body to a point on the first one."""
    stage.define_prim(path, kind)
    if bodies[0].byte_length():
        set_relationship_targets(stage, path, "physics:body0", [bodies[0]])
    set_relationship_targets(stage, path, "physics:body1", [bodies[1]])
    set_values(
        stage,
        [
            AttributeEdit(
                path,
                "physics:localPos0",
                Value.floating("point3f", [0, 0, z]),
                .default,
            ),
            AttributeEdit(
                path,
                "physics:localRot0",
                Value.floating("quatf", [1, 0, 0, 0]),
                .default,
            ),
        ],
    )


def add_drive(
    mut stage: Stage, path: String, instance: String, stiffness: Float64
) raises:
    stage.apply_schema(path, "PhysicsDriveAPI", instance)
    var prefix = String("drive:", instance, ":physics:")
    stage.set_text(path, prefix + "type", "acceleration")
    stage.set_float(path, prefix + "stiffness", stiffness)
    stage.set_float(path, prefix + "damping", stiffness / 10)
    stage.set_float(path, prefix + "maxForce", 80)


def write_robot(filename: String) raises:
    var stage = Stage(filename, create=True)
    set_metadata(stage, "upAxis", Metadata(token("Z")))
    set_metadata(
        stage, "metersPerUnit", Metadata(Value.floating("double", [1]))
    )
    stage.set_time_range(0, 48)
    stage.define_prim("/Physics", "PhysicsScene")
    stage.define_prim("/Robot", "Xform")
    stage.set_default_prim("/Robot")
    stage.define_prim("/Robot/Grip", "Material")
    stage.apply_schema("/Robot/Grip", "PhysicsMaterialAPI")
    stage.set_float("/Robot/Grip", "physics:staticFriction", 0.9)
    stage.set_float("/Robot/Grip", "physics:dynamicFriction", 0.8)

    add_link(stage, "/Robot/Base", 0, 0.2, 5)
    add_link(stage, "/Robot/Arm", 0.2, 0.4, 2)
    add_link(stage, "/Robot/Hand", 0.6, 0.1, 0.5)

    add_joint(
        stage,
        "/Robot/Mount",
        "PhysicsFixedJoint",
        [String(""), String("/Robot/Base")],
        0,
    )
    stage.apply_schema("/Robot/Mount", "PhysicsArticulationRootAPI")
    # A solver-specific schema works without its plugin, but only on request.
    stage.apply_schema(
        "/Robot/Mount", "PhysxArticulationAPI", allow_unregistered=True
    )
    create_attribute(
        stage,
        "/Robot/Mount",
        "physxArticulation:solverPositionIterationCount",
        "int",
        custom=False,
    )
    stage.set_value(
        "/Robot/Mount",
        "physxArticulation:solverPositionIterationCount",
        Value.signed("int", [16]),
    )

    var elbow = String("/Robot/Elbow")
    add_joint(
        stage,
        elbow,
        "PhysicsRevoluteJoint",
        [String("/Robot/Base"), String("/Robot/Arm")],
        0.2,
    )
    stage.set_text(elbow, "physics:axis", "Y")
    stage.set_float(elbow, "physics:lowerLimit", -90)
    stage.set_float(elbow, "physics:upperLimit", 120)
    add_drive(stage, elbow, "angular", 400)
    # The target follows a trajectory, one keyframe per second.
    for i in range(3):
        stage.set_float(
            elbow,
            "drive:angular:physics:targetPosition",
            Float64(30 * i),
            TimeCode.at(Float64(24 * i)),
        )

    var slide = String("/Robot/Slide")
    add_joint(
        stage,
        slide,
        "PhysicsPrismaticJoint",
        [String("/Robot/Arm"), String("/Robot/Hand")],
        0.4,
    )
    stage.set_text(slide, "physics:axis", "Z")
    stage.set_float(slide, "physics:lowerLimit", 0)
    stage.set_float(slide, "physics:upperLimit", 0.15)
    add_drive(stage, slide, "linear", 900)
    stage.save()


def print_robot(filename: String) raises:
    var stage = Stage(filename)
    var physics = PhysicsSnapshot(stage, check_issues=True)
    for issue in physics.issues():
        print("ISSUE", issue.severity, issue.code, issue.path)
    var robot = ArticulationSnapshot(physics, "/Robot/Mount")
    var bodies = robot.bodies()
    for i in range(len(bodies)):
        print("BODY", bodies[i], robot.masses()[i], robot.parents()[i])
    for path in robot.joints():
        var kind = stage.prim_type(path)
        if kind == "PhysicsFixedJoint":
            continue
        var joint = read_joint(stage, path, TimeCode.at(36))
        print(
            "JOINT",
            path,
            joint.axis,
            joint.lower_limit,
            joint.upper_limit,
            joint.drive.target_position,
        )
    var iterations = stage.read_value(
        "/Robot/Mount", "physxArticulation:solverPositionIterationCount"
    ).as_int()
    print("ITERATIONS", iterations)


def main() raises:
    var args = argv()
    if len(args) != 2:
        raise Error("Usage: robot_scene OUTPUT")
    write_robot(args[1])
    print_robot(args[1])
