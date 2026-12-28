# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Vendor columns, written state, instanced physics, lights and mesh materials."""
from std.collections import ImmSpan
from std.math import isnan
from std.utils.numerics import inf
from std.sys import argv
from std.testing import assert_almost_equal, assert_equal, assert_true
from usd_mojo import (
    AttributeColumn,
    AttributeEdit,
    ColumnWriter,
    EditTarget,
    InstancedPhysics,
    Layer,
    LocalMatrixEdit,
    MeshBatch,
    PhysicsSnapshot,
    PoseWriter,
    Stage,
    TimeCode,
    UsdErrorKind,
    Value,
    create_attribute,
    find_prims,
    property_names,
    read_light,
    read_render_product,
    read_render_settings,
    set_local_matrices,
    set_values,
)


def near(actual: Float64, wanted: Float64) raises:
    assert_almost_equal(actual, wanted, atol=1e-6)


def check_columns(filename: String) raises:
    var stage = Stage(filename)
    var joints = find_prims(stage, type_name="PhysicsJoint")
    assert_equal(len(joints), 3)
    assert_equal(joints[2], "/World/Joints/Third")
    assert_equal(len(find_prims(stage, type_name="IsaacImuSensor")), 1)
    assert_equal(
        find_prims(stage, schema="PhysxJointAPI")[0], "/World/Joints/First"
    )
    # With and without the instance of a multiple-apply schema.
    assert_equal(len(find_prims(stage, schema="PhysicsJointStateAPI")), 1)
    assert_equal(
        len(find_prims(stage, schema="PhysicsJointStateAPI:angular")), 1
    )
    assert_equal(
        len(find_prims(stage, schema="PhysicsJointStateAPI:linear")), 0
    )
    assert_equal(len(find_prims(stage, property="physxJoint:")), 2)
    assert_equal(len(find_prims(stage, property="physxJoint:enabled")), 1)
    assert_equal(
        len(find_prims(stage, "/World/Joints", schema="PhysicsRigidBodyAPI")), 0
    )
    assert_equal(len(find_prims(stage, schema="PhysicsRigidBodyAPI")), 9)
    assert_equal(
        len(
            find_prims(
                stage,
                schema="PhysicsRigidBodyAPI",
                include_instance_proxies=True,
            )
        ),
        11,
    )
    # A root inside an instance does not bypass the option.
    assert_equal(
        len(
            find_prims(stage, "/World/Copy/Base", schema="PhysicsRigidBodyAPI")
        ),
        0,
    )
    var names = property_names(stage, joints, "physxJoint:")
    assert_equal(len(names), 3)
    assert_equal(names[1], "physxJoint:jointFriction")
    assert_true("vendor:partners" in property_names(stage, joints))

    var speed = AttributeColumn(
        stage, joints, "physxJoint:maxJointVelocity", "float"
    )
    assert_equal(len(speed), 3)
    assert_equal(speed.view[DType.float32]()[1], 45)
    assert_true(isnan(speed.view[DType.float32]()[2]))
    assert_equal(speed.states()[0], 2)
    assert_equal(speed.states()[2], 0)
    # A block is no value, a schema fallback is one.
    var friction = AttributeColumn(
        stage, joints, "physxJoint:jointFriction", "float"
    )
    assert_equal(friction.states()[1], 0)
    assert_true(isnan(friction.view[DType.float32]()[1]))
    var enabled = AttributeColumn(stage, joints, "physics:jointEnabled", "bool")
    assert_equal(enabled.states()[2], 1)
    assert_equal(enabled.view[DType.uint8]()[2], 1)
    var frame = AttributeColumn(stage, joints, "vendor:frame", "quatf")
    assert_equal(frame.components_per_element(), 4)
    assert_equal(frame.view[DType.float32]()[0], 0.5)
    assert_equal(frame.view[DType.float32]()[2], -0.5)
    assert_true(isnan(frame.view[DType.float32]()[4]))
    var mode = AttributeColumn(stage, joints, "vendor:mode", "token")
    assert_equal(len(mode.texts()), 3)
    assert_equal(mode.texts()[0], "fast")
    assert_equal(mode.texts()[1], "")
    var gains = AttributeColumn(stage, joints, "vendor:gains", "float[]")
    assert_equal(gains.offsets()[1], 3)
    assert_equal(gains.offsets()[3], 3)
    # An empty array is a value.
    assert_equal(gains.states()[1], 2)
    assert_equal(gains.states()[2], 0)
    var partners = AttributeColumn(stage, joints, "vendor:partners", "rel")
    assert_equal(partners.offsets()[1], 2)
    assert_equal(partners.texts()[1], "/World/Joints/Third")
    assert_equal(partners.states()[1], 0)
    assert_equal(len(AttributeColumn(stage, List[String](), "any", "float")), 0)
    var rejected = 0
    try:
        _ = AttributeColumn(
            stage, joints, "physxJoint:maxJointVelocity", "double"
        )
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
        assert_true("/World/Joints/First" in e.message)
    try:
        _ = AttributeColumn(stage, joints, "vendor:partners", "token")
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
    try:
        _ = speed.view[DType.float64]()
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
    try:
        _ = speed.texts()
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
    try:
        _ = find_prims(stage)
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    assert_equal(rejected, 5)


def check_column_writer(filename: String, output: String) raises:
    var stage = Stage(filename)
    var joints: List[String] = ["/World/Joints/First", "/World/Joints/Second"]
    var name = String("state:angular:physics:position")
    var writer = ColumnWriter(stage, joints, name, "float")
    assert_equal(len(writer), 2)
    # Creating the writer edits nothing.
    assert_equal(AttributeColumn(stage, joints, name, "float").states()[1], 0)
    var values: List[Float32] = [1.5, -2]
    writer.write(stage, ImmSpan(values))
    var found = AttributeColumn(stage, joints, name, "float")
    assert_equal(found.view[DType.float32]()[0], 1.5)
    assert_equal(found.view[DType.float32]()[1], -2)
    values = [3, 4]
    writer.write(stage, ImmSpan(values))
    assert_equal(
        AttributeColumn(stage, joints, name, "float").view[DType.float32]()[1],
        4,
    )
    for step in range(3):
        values = [Float32(step), Float32(10 * step)]
        writer.write(stage, ImmSpan(values), TimeCode.at(Float64(step)))
    assert_equal(
        AttributeColumn(stage, joints, name, "float", TimeCode.at(1.5)).view[
            DType.float32
        ]()[1],
        15,
    )
    var rejected = 0
    try:
        writer.write(stage, ImmSpan(values)[0:1], TimeCode.at(9))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    var wide: List[Float64] = [1, 2]
    try:
        writer.write(stage, ImmSpan(wide), TimeCode.at(9))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
    try:
        _ = ColumnWriter(stage, joints, "vendor:mode", "token")
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.unsupported)
    try:
        _ = ColumnWriter(stage, joints, name, "double")
    except e:
        rejected += 1
    try:
        _ = ColumnWriter(
            stage, ["/World/Copy/Base"], "physics:velocity", "vector3f"
        )
    except e:
        rejected += 1
        assert_true("instanceable" in e.message)
    var other = Stage(filename)
    try:
        writer.write(other, ImmSpan(values), TimeCode.at(9))
    except e:
        rejected += 1
    stage.export(output)
    # The session layer is stronger than the root layer.
    var root = EditTarget(stage)
    var session = Layer(stage, session=True)
    EditTarget(stage, session).apply(stage)
    create_attribute(stage, joints[1], "vendor:speed", "float")
    stage.set_float(joints[1], "vendor:speed", 5)
    root.apply(stage)
    var hidden = ColumnWriter(stage, joints, "vendor:speed", "float")
    try:
        hidden.write(stage, ImmSpan(values))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
        assert_true(joints[1] in e.message)
    # A stronger layer with time samples only still hides sampled writes after a default write.
    EditTarget(stage, session).apply(stage)
    create_attribute(stage, joints[1], "vendor:sampled", "float")
    stage.set_float(joints[1], "vendor:sampled", 5, TimeCode.at(1))
    root.apply(stage)
    var sampled_hidden = ColumnWriter(stage, joints, "vendor:sampled", "float")
    sampled_hidden.write(stage, ImmSpan(values))
    try:
        sampled_hidden.write(stage, ImmSpan(values), TimeCode.at(1))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
        assert_true(joints[1] in e.message)
    assert_equal(rejected, 8)


def poses(
    snapshot: PhysicsSnapshot, paths: List[String], name: String
) raises -> List[Float64]:
    var result = List[Float64]()
    var items = snapshot.descriptors()
    for path in paths:
        for i in range(len(items)):
            if items[i].path == path and items[i].kind == "RigidBody":
                var value = snapshot.value(i, name)
                for x in value.numbers:
                    result.append(x)
    return result^


def check_poses(filename: String, output: String) raises:
    var stage = Stage(filename)
    var paths: List[String] = [
        "/World/Rig/Base/Frame/Nested",
        "/World/Rig/Base",
        "/World/Loose",
        "/World/Cart/Load",
    ]
    var before = PhysicsSnapshot(stage)
    var scales = poses(before, paths, "scale")
    assert_equal(len(scales), 12)
    var matrices = stage.world_transforms(paths)
    var writer = PoseWriter(stage, paths)
    assert_equal(len(writer), 4)
    # Writing the pose the parser reports changes nothing.
    var p = poses(before, paths, "position")
    var q = poses(before, paths, "orientation")
    writer.write(stage, ImmSpan(p), ImmSpan(q))
    var same = stage.world_transforms(paths)
    for i in range(len(matrices)):
        assert_almost_equal(same[i], matrices[i], atol=1e-5)
    # New poses; a longer quaternion has the same direction.
    p = [1, 2, 3, -4, 5, 6, 7, 8, 9, 0, 0, 1]
    q = [1, 0, 0, 0, 0, 0, 0, 1, 0.5, 0.5, 0.5, 0.5, 2, 2, 0, 0]
    writer.write(stage, ImmSpan(p), ImmSpan(q))
    var after = PhysicsSnapshot(stage)
    var found_p = poses(after, paths, "position")
    var found_q = poses(after, paths, "orientation")
    var found_s = poses(after, paths, "scale")
    for i in range(12):
        assert_almost_equal(found_p[i], p[i], atol=1e-5)
        assert_almost_equal(found_s[i], scales[i], atol=1e-5)
    for i in range(4):
        var dot = Float64(0)
        var length = Float64(0)
        for k in range(4):
            dot += found_q[4 * i + k] * q[4 * i + k]
            length += q[4 * i + k] * q[4 * i + k]
        assert_almost_equal(abs(dot) / length**0.5, 1, atol=1e-6)
    # A sheared prim keeps its shear.
    var sheared: List[String] = ["/World/Stretched/Sheared"]
    var shear = stage.world_transforms(sheared)
    var skew = PoseWriter(stage, sheared)
    var sp: List[Float32] = [5, 0, 0]
    var sq: List[Float32] = [1, 0, 0, 0]
    skew.write(stage, ImmSpan(sp), ImmSpan(sq))
    var moved = stage.world_transforms(sheared)
    near(moved[12], 5)
    var volume = Float64(0)
    var wanted = Float64(0)
    for i in range(12):
        if i % 4 != 3:
            volume += moved[i] * moved[i]
            wanted += shear[i] * shear[i]
    near(volume, wanted)

    var rejected = 0
    var broken = q.copy()
    broken[4] = 0
    broken[5] = 0
    broken[6] = 0
    broken[7] = 0
    try:
        writer.write(stage, ImmSpan(p), ImmSpan(broken))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_data)
        assert_true("/World/Rig/Base" in e.message)
    broken[4] = inf[DType.float64]()
    try:
        writer.write(stage, ImmSpan(p), ImmSpan(broken))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_data)
    try:
        writer.write(stage, ImmSpan(p)[0:3], ImmSpan(q))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    try:
        _ = PoseWriter(stage, ["/World/Copy/Base"])
    except e:
        rejected += 1
        assert_true("instanceable" in e.message)
    try:
        _ = PoseWriter(stage, ["/World/Loose", "/World/Loose"])
    except e:
        rejected += 1
    try:
        _ = PoseWriter(stage, ["/Panels/Steel"])
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
    # The session layer is stronger than the root layer.
    var root = EditTarget(stage)
    var session = Layer(stage, session=True)
    EditTarget(stage, session).apply(stage)
    set_values(
        stage,
        [
            AttributeEdit(
                "/World/Loose",
                "xformOpOrder",
                Value.text("token[]", List[String]()),
                .default,
            )
        ],
    )
    root.apply(stage)
    var hidden = PoseWriter(stage, ["/World/Loose"])
    try:
        hidden.write(stage, ImmSpan(p)[0:3], ImmSpan(q)[0:4])
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    # Stronger time samples only on a pose op still hide sampled writes after a default write.
    EditTarget(stage, session).apply(stage)
    set_values(
        stage,
        [
            AttributeEdit(
                "/World/Cart/Load",
                "xformOp:translate:usd_mojo",
                Value.floating("double3", [9, 9, 9]),
                TimeCode.at(1),
            )
        ],
    )
    root.apply(stage)
    var sampled_pose = PoseWriter(stage, ["/World/Cart/Load"])
    sampled_pose.write(stage, ImmSpan(p)[0:3], ImmSpan(q)[0:4])
    try:
        sampled_pose.write(
            stage, ImmSpan(p)[0:3], ImmSpan(q)[0:4], TimeCode.at(1)
        )
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    assert_equal(rejected, 8)

    # A recording on a cart that moves by itself, checked again by the SDK.
    var recording = Stage(filename)
    var bodies: List[String] = ["/World/Cart/Load", "/World/Rig/Base"]
    var recorder = PoseWriter(recording, bodies)
    for step in range(11):
        var x = Float64(step)
        var rp: List[Float64] = [1, x, 0, x, 0, 2]
        var half = Float64(0.7071067811865476)
        var rq: List[Float64] = [1, 0, 0, 0, 1, 0, 0, 0]
        if step >= 5:
            rq = [half, 0, 0, half, half, half, 0, 0]
        recorder.write(recording, ImmSpan(rp), ImmSpan(rq), TimeCode.at(x))
    recording.export(output)


def check_instances(filename: String, output: String) raises:
    var stage = Stage(filename)
    var path = String("/World/Field/Crates")
    var skipped = 0
    for issue in PhysicsSnapshot(
        stage, ["/World/Field"], List[String](), check_issues=True
    ).issues():
        if issue.code == "skipped_instancer":
            skipped += 1
            assert_true(issue.path.startswith("/World/Field/"))
            assert_equal(issue.severity, "error")
    assert_equal(skipped, 3)
    var crates = InstancedPhysics(stage, path)
    # Instance 3 is invisible; the box of a crate belongs to its body.
    assert_equal(len(crates), 3)
    var items = crates.physics.descriptors()
    assert_equal(items[Int(crates.descriptors()[0])].kind, "RigidBody")
    assert_equal(items[Int(crates.descriptors()[1])].kind, "CubeShape")
    assert_equal(crates.is_body()[1], 0)
    assert_equal(crates.instances()[2], 2)
    assert_equal(crates.ids()[2], 12)
    var mass = crates.physics.value(Int(crates.descriptors()[0]), "mass")
    assert_equal(mass.numbers[0], 3)
    # The field turns X into Y and is 100 units away.
    var wanted: List[Float64] = [100, 0, 1, 99, 5, 0, 97, 0, 2]
    for i in range(9):
        near(crates.positions()[i], wanted[i])
    near(crates.scales()[0], 1)
    near(crates.scales()[6], 2)
    near(abs(crates.orientations()[0]), 0.7071067811865476)
    near(crates.transforms()[12], 100)
    near(Float64(crates.linear_velocities()[1]), 1)
    assert_true(isnan(crates.angular_velocities()[0]))

    # The captured state is a fixed point.
    var p = List[Float64]()
    var q = List[Float64]()
    for x in crates.positions():
        p.append(x)
    for x in crates.orientations():
        q.append(x)
    crates.write(stage, ImmSpan(p), ImmSpan(q))
    var again = InstancedPhysics(stage, path)
    for i in range(48):
        assert_almost_equal(
            again.transforms()[i], crates.transforms()[i], atol=1e-4
        )
    p = [1, 2, 3, 0, 0, 0, 4, 5, 6]
    q = [1, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0]
    crates.write(stage, ImmSpan(p), ImmSpan(q), TimeCode.at(1))
    var moved = InstancedPhysics(stage, path, TimeCode.at(1))
    for i in range(9):
        if i // 3 != 1:
            assert_almost_equal(moved.positions()[i], p[i], atol=1e-4)
    near(abs(moved.orientations()[9]), 1)
    assert_almost_equal(moved.scales()[6], 2, atol=1e-5)
    # The static post stays where it was.
    near(moved.positions()[4], 5)
    var grass = InstancedPhysics(stage, "/World/Field/Grass")
    assert_equal(len(grass), 0)
    var grass_before = Layer(stage).content()
    var empty_f: List[Float32] = []
    grass.write(stage, ImmSpan(empty_f), ImmSpan(empty_f))
    assert_equal(Layer(stage).content(), grass_before)
    var rejected = 0
    var readable = 0
    # Unreadable prototypes fail instead of giving no rows.
    for name in ["Hidden", "Outer", "Pairs"]:
        try:
            var pairs = InstancedPhysics(
                stage, String("/World/Unsupported/", name)
            )
            readable += len(pairs)
            var place: List[Float32] = [0, 0, 0, 0, 0, 0]
            var turn: List[Float32] = [1, 0, 0, 0, 1, 0, 0, 0]
            pairs.write(stage, ImmSpan(place), ImmSpan(turn))
        except e:
            rejected += 1
            assert_equal(e.kind, UsdErrorKind.unsupported)
    try:
        _ = InstancedPhysics(stage, "/World/Field")
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
    try:
        crates.write(stage, ImmSpan(p)[0:3], ImmSpan(q))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    assert_equal(rejected, 5)
    # Two bodies in one instance can be read, but not written.
    assert_equal(readable, 2)
    stage.export(output)


def check_rotors(filename: String) raises:
    var stage = Stage(filename)
    var path = String("/World/Field/Rotors")
    var rotors = InstancedPhysics(stage, path)
    assert_equal(len(rotors), 2)
    # The blade is 3 units along Y; turning adds -3 * pi / 2 along X. The field
    # then turns X into Y.
    assert_almost_equal(
        Float64(rotors.linear_velocities()[1]), 1 - 4.71238898, atol=2e-3
    )
    var foreign = 0
    for issue in PhysicsSnapshot(stage, check_issues=True).issues():
        if issue.code == "parsed_prototype":
            foreign += 1
            assert_equal(issue.path, "/World/Unsupported/Apart")
    assert_equal(foreign, 1)
    # Rounded rotations are not shear, and the default pose survives a recording.
    var p = List[Float64]()
    var q = List[Float64]()
    for x in rotors.positions():
        p.append(x + 1)
    for x in rotors.orientations():
        q.append(x)
    rotors.write(stage, ImmSpan(p), ImmSpan(q), TimeCode.at(5))
    var before = InstancedPhysics(stage, path)
    var after = InstancedPhysics(stage, path, TimeCode.at(5))
    for i in range(6):
        near(before.positions()[i], rotors.positions()[i])
        assert_almost_equal(after.positions()[i], p[i], atol=1e-3)
    for i in range(8):
        near(before.orientations()[i], rotors.orientations()[i])
    # USD interpolates the poses and no longer extrapolates old velocities.
    assert_true(isnan(after.linear_velocities()[0]))
    assert_true(not isnan(before.linear_velocities()[0]))
    p[0] += 10
    rotors.write(stage, ImmSpan(p), ImmSpan(q), TimeCode.at(15))
    var between = InstancedPhysics(stage, path, TimeCode.at(10))
    assert_almost_equal(between.positions()[0], p[0] - 5, atol=1e-3)
    var beyond = InstancedPhysics(stage, path, TimeCode.at(30))
    assert_almost_equal(beyond.positions()[0], p[0], atol=1e-3)


def check_interruptions(filename: String) raises:
    var stage = Stage(filename)
    var paths: List[String] = ["/World/Rig/Base", "/World/Loose"]
    var original = stage.world_transforms(paths)
    var session = Layer(stage, session=True)
    EditTarget(stage, session).apply(stage)
    var writer = PoseWriter(stage, paths)
    var p: List[Float64] = [1, 2, 3, 4, 5, 6]
    var q: List[Float64] = [1, 0, 0, 0, 1, 0, 0, 0]
    writer.write(stage, ImmSpan(p), ImmSpan(q), TimeCode.at(1))
    # A recording does not move the prims at the default time.
    var default = stage.world_transforms(paths)
    for i in range(32):
        near(default[i], original[i])
    # Emptying the layer between two writes must not lose the next one.
    session.replace_content("#usda 1.0\n")
    writer.write(stage, ImmSpan(p), ImmSpan(q))
    var moved = stage.world_transforms(paths)
    near(moved[12], 1)
    near(moved[30], 6)

    # A failed first write does not break the following ones.
    stage = Stage(filename)
    var single: List[String] = ["/World/Loose/Child"]
    stage.define_prim(single[0], "Xform")
    var shrunk: List[Float64] = [2, 0, 0, 0, 0, 2, 0, 0, 0, 0, 2, 0, 0, 0, 0, 1]
    var plain: List[Float64] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    var late = PoseWriter(stage, single)
    set_local_matrices(
        stage, [LocalMatrixEdit("/World/Loose", shrunk^, .default)]
    )
    var rejected = 0
    var p1: List[Float64] = [7, 8, 9]
    var q1: List[Float64] = [1, 0, 0, 0]
    try:
        late.write(stage, ImmSpan(p1), ImmSpan(q1))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.unsupported)
    set_local_matrices(
        stage, [LocalMatrixEdit("/World/Loose", plain^, .default)]
    )
    late.write(stage, ImmSpan(p1), ImmSpan(q1))
    near(stage.world_transforms(single)[13], 8)

    # A hidden write raises even if it repeats the current value.
    var joints: List[String] = ["/World/Joints/First"]
    var name = String("physxJoint:maxJointVelocity")
    var root = EditTarget(stage)
    var above = Layer(stage, session=True)
    EditTarget(stage, above).apply(stage)
    stage.set_float(joints[0], name, 90)
    set_values(
        stage,
        [
            AttributeEdit(
                "/World/Loose/Child",
                "xformOpOrder",
                Value.text(
                    "token[]",
                    ["xformOp:translate:usd_mojo", "xformOp:orient:usd_mojo"],
                ),
                .default,
            )
        ],
    )
    root.apply(stage)
    var repeated: List[Float32] = [90]
    var column = ColumnWriter(stage, joints, name, "float")
    try:
        column.write(stage, ImmSpan(repeated))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    try:
        late.write(stage, ImmSpan(p1), ImmSpan(q1))
        var hidden = PoseWriter(stage, single)
        hidden.write(stage, ImmSpan(p1), ImmSpan(q1))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    assert_equal(rejected, 3)


def check_mapped_time(output: String) raises:
    """Time codes as values pass through the offset of a sublayer."""
    var stage = Stage(output, create=True)
    stage.define_prim("/Clock", "Xform")
    var base = Layer(stage)
    var shifted = Layer(String(output, ".sub.usda"), create=True)
    base.set_sublayers([shifted.identifier()])
    base.set_sublayer_offset(0, 10)
    EditTarget(stage, shifted).apply(stage)
    var clock: List[String] = ["/Clock"]
    var writer = ColumnWriter(stage, clock, "vendor:start", "timecode")
    var start: List[Float64] = [3]
    writer.write(stage, ImmSpan(start))
    near(
        AttributeColumn(stage, clock, "vendor:start", "timecode").view[
            DType.float64
        ]()[0],
        3,
    )


def check_rendering(filename: String) raises:
    var stage = Stage(filename)
    var lights = find_prims(stage, schema="LightAPI")
    assert_equal(len(lights), 4)
    var lamp = read_light(stage, "/Lights/Lamp")
    assert_equal(lamp.type_name, "SphereLight")
    near(lamp.emission.x, 40)
    near(lamp.emission.z, 10)
    near(lamp.color.y, 0.5)
    near(lamp.world_transform[14], 5)
    near(lamp.radius, 0.25)
    near(lamp.cone_angle, 40)
    assert_true(lamp.normalize and not lamp.casts_shadow)
    assert_true(isnan(lamp.width))
    assert_equal(len(lamp.ignored_inputs), 0)
    # Old names have no effect in OpenUSD and are reported.
    var old = read_light(stage, "/Lights/Old")
    near(old.intensity, 1)
    near(old.height, 2)
    assert_equal(len(old.ignored_inputs), 2)
    assert_true("intensity" in old.ignored_inputs)
    assert_true("width" in old.ignored_inputs)
    assert_true(old.casts_shadow)
    var sun = read_light(stage, "/Lights/Sun")
    assert_true(sun.enable_color_temperature)
    assert_true(sun.emission.x > sun.emission.z)
    var sky = read_light(stage, "/Lights/Sky")
    assert_equal(sky.texture.authored, "sky.hdr")
    assert_equal(sky.texture_format, "latlong")
    print("LIGHT", sun.emission.x, sun.emission.y, sun.emission.z)

    var alone = read_render_product(stage, "/Render/Alone")
    assert_equal(alone.camera, "/Eye")
    assert_equal(alone.width, 640)
    # The default policy expands the 2:1 aperture to the square image.
    near(alone.horizontal_aperture, 20)
    near(alone.vertical_aperture, 20)
    assert_equal(len(alone.variables), 2)
    assert_equal(alone.variables[1].source_name, "distance_to_camera")
    assert_equal(alone.variables[1].data_type, "float")
    near(alone.data_window[3], 1)
    var lost = read_render_product(stage, "/Render/Lost")
    assert_equal(lost.camera, "/Missing")
    near(lost.vertical_aperture, 0)
    var products = read_render_settings(stage, "/Render/Settings")
    assert_equal(len(products), 2)
    assert_equal(products[0].width, 640)
    near(products[0].vertical_aperture, 20)
    # The second product takes its resolution from the settings.
    assert_equal(products[1].width, 800)
    near(products[1].vertical_aperture, 5)
    var rejected = 0
    try:
        _ = read_light(stage, "/Eye")
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
    try:
        _ = read_render_product(stage, "/Eye")
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
    try:
        _ = read_render_settings(stage, "/Render/Alone")
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
    assert_equal(rejected, 3)


def check_products(filename: String) raises:
    """A single product must resolve exactly as the SDK does for settings."""
    var stage = Stage(filename)
    var products = read_render_settings(stage, "/Render/Settings")
    assert_true(len(products) >= 40)
    for item in products:
        var own = read_render_product(stage, item.path)
        assert_equal(own.width, item.width)
        assert_equal(own.height, item.height)
        assert_equal(own.camera, item.camera)
        near(own.pixel_aspect_ratio, item.pixel_aspect_ratio)
        near(own.horizontal_aperture, item.horizontal_aperture)
        near(own.vertical_aperture, item.vertical_aperture)
        assert_equal(own.disable_motion_blur, item.disable_motion_blur)
        assert_equal(own.disable_depth_of_field, item.disable_depth_of_field)
        assert_equal(own.product_type, item.product_type)
        assert_equal(
            own.aspect_ratio_conform_policy, item.aspect_ratio_conform_policy
        )
        for i in range(4):
            near(own.data_window[i], item.data_window[i])


def check_materials(filename: String) raises:
    var stage = Stage(filename)
    var batch = MeshBatch(stage, "/Panels", include_materials=True)
    var paths = batch.paths()
    assert_equal(len(paths), 4)
    var materials = batch.materials()
    # The rubber of both instances is one material.
    assert_equal(len(materials), 3)
    var steel = Int32(-1)
    var glass = Int32(-1)
    var rubber = Int32(-1)
    for i in range(3):
        if materials[i] == "/Panels/Steel":
            steel = Int32(i)
        elif materials[i] == "/Panels/Glass":
            glass = Int32(i)
        else:
            assert_true(materials[i].endswith("/Rubber"))
            rubber = Int32(i)
    for i in range(4):
        var record = Int(batch.face_records()[i])
        var whole = batch.mesh_materials()[i]
        if paths[i] == "/Panels/Bare":
            assert_equal(record, -1)
            assert_equal(whole, -1)
            continue
        var start = Int(batch.face_material_offsets()[record])
        var faces = batch.face_materials()
        if paths[i] == "/Panels/Window":
            assert_equal(whole, steel)
            assert_equal(faces[start], steel)
            assert_equal(faces[start + 1], glass)
            assert_equal(faces[start + 2], steel)
        else:
            # One geometry, but the instances inherit different materials.
            assert_equal(
                whole, steel if paths[i] == "/Panels/Left/Sheet" else glass
            )
            assert_equal(faces[start], rubber)
            assert_equal(faces[start + 1], whole)
    assert_equal(len(MeshBatch(stage, "/Panels").mesh_materials()), 0)
    var rejected = False
    try:
        _ = MeshBatch(
            stage, "/Panels", include_materials=True, material_purpose="wrong"
        )
    except e:
        rejected = True
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    assert_true(rejected)


def check_edge_cases(filename: String, directory: String) raises:
    var edge_file = String(directory, "/edge_cases.usda")
    var layer = Layer(edge_file, create=True)
    layer.replace_content(
        '#usda 1.0\n'
        'def DistantLight "NanLamp"\n{\n'
        "    bool inputs:enableColorTemperature = true\n"
        "    float inputs:colorTemperature = None\n"
        "}\n"
        'def Camera "Cam"\n{\n'
        "    float horizontalAperture = 24\n"
        "    float verticalAperture = 16\n"
        "}\n"
        'def RenderProduct "BlockedAspect"\n{\n'
        "    rel camera = </Cam>\n"
        "    int2 resolution = (640, 480)\n"
        "    float pixelAspectRatio = None\n"
        "}\n"
        'def Xform "Uniform"\n{\n'
        "    custom uniform float fixed = 1\n"
        "}\n"
    )
    layer.save()
    var stage = Stage(edge_file)
    # Blocked colorTemperature must produce NaN emission without crashing.
    var lamp = read_light(stage, "/NanLamp")
    assert_true(lamp.enable_color_temperature)
    assert_true(isnan(lamp.color_temperature))
    assert_true(isnan(lamp.emission.x))
    assert_true(isnan(lamp.emission.y))
    assert_true(isnan(lamp.emission.z))
    # Blocked pixelAspectRatio must stay initialized at the USD default 1.0.
    var product = read_render_product(stage, "/BlockedAspect")
    near(product.pixel_aspect_ratio, 1.0)
    assert_true(product.horizontal_aperture > 0)
    # Time samples on uniform attributes must be rejected before mutating.
    var rejected = 0
    var writer = ColumnWriter(stage, [String("/Uniform")], "fixed", "float")
    var one: List[Float32] = [2]
    try:
        writer.write(stage, ImmSpan(one), TimeCode.at(1))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    try:
        set_values(
            stage,
            [
                AttributeEdit(
                    "/Uniform",
                    "fixed",
                    Value.floating("float", [3]),
                    TimeCode.at(2),
                )
            ],
        )
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    near(stage.read_float("/Uniform", "fixed"), 1.0)
    # Writing an identical instancer pose below a stronger session opinion must raise.
    var inst_stage = Stage(filename)
    var crates = InstancedPhysics(inst_stage, "/World/Field/Crates")
    var p = List[Float64]()
    var q = List[Float64]()
    for x in crates.positions():
        p.append(x)
    for x in crates.orientations():
        q.append(x)
    var root = EditTarget(inst_stage)
    var session = Layer(inst_stage, session=True)
    EditTarget(inst_stage, session).apply(inst_stage)
    crates.write(inst_stage, ImmSpan(p), ImmSpan(q))
    root.apply(inst_stage)
    try:
        crates.write(inst_stage, ImmSpan(p), ImmSpan(q))
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    assert_equal(rejected, 3)


def main() raises:
    var filename = String(argv()[1])
    var directory = String(argv()[2])
    check_columns(filename)
    check_column_writer(filename, String(directory, "/columns.usda"))
    check_poses(filename, String(directory, "/poses.usda"))
    check_instances(filename, String(directory, "/instances.usda"))
    check_rotors(filename)
    check_interruptions(filename)
    check_mapped_time(String(directory, "/clock.usda"))
    check_rendering(filename)
    check_products(String(directory, "/products.usda"))
    check_materials(filename)
    check_edge_cases(filename, directory)
    print("PASS simulation columns, state, instances, rendering and materials")
