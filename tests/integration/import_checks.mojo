# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Input that OpenUSD drops or reinterprets silently must stay visible."""
from std.sys import argv
from std.testing import assert_equal, assert_true
from usd_mojo import (
    LayerDependency,
    PhysicsIssue,
    PhysicsSnapshot,
    ResolverContext,
    Stage,
    UsdErrorKind,
    layer_dependencies,
)


def check_schemas(stage: Stage) raises:
    var names = stage.applied_schemas("/World/Box")
    var expected: List[String] = [
        "PhysicsRigidBodyAPI",
        "PhysicsCollisionAPI",
        "PhysxRigidBodyAPI",
        "NewtonThingAPI:left",
    ]
    assert_equal(len(names), len(expected))
    for i in range(len(expected)):
        assert_equal(names[i], expected[i])
    assert_true(stage.has_schema("/World/Box", "PhysxRigidBodyAPI"))
    assert_true(not stage.has_schema("/World/Turned", "PhysxRigidBodyAPI"))
    assert_equal(
        stage.closest_schema("/World/Box", "PhysxRigidBodyAPI"),
        String("/World/Box"),
    )


def inverted(snapshot: PhysicsSnapshot, path: String) raises -> Int:
    var records = snapshot.descriptors()
    for i in range(len(records)):
        if records[i].path == path and records[i].kind == "CollisionGroup":
            var value = snapshot.value(i, "invertFilteredGroups")
            return Int(value.unsigned_integers[0])
    raise Error("Missing collision group")


def expect_issue(
    issues: List[PhysicsIssue],
    index: Int,
    path: String,
    property: String,
    severity: String,
    code: String,
) raises:
    ref issue = issues[index]
    assert_equal(issue.path, path)
    assert_equal(issue.property, property)
    assert_equal(issue.severity, severity)
    assert_equal(issue.code, code)
    assert_true(issue.message.byte_length() > 0)


def retained(path: String) raises -> PhysicsSnapshot:
    var stage = Stage(path)
    return PhysicsSnapshot(stage, check_issues=True)


def check_physics(filename: String, chain: String, clean: String) raises:
    var snapshot = retained(filename)
    assert_equal(inverted(snapshot, "/World/PlainGroup"), 0)
    assert_equal(inverted(snapshot, "/World/InvertedGroup"), 1)
    var issues = snapshot.issues()
    for issue in issues:
        print(
            issue.severity,
            issue.code,
            issue.path,
            issue.property,
            issue.message,
        )
    # Two-sided and prismatic limits, known drives and a rotation above a
    # transform reset are parsed as authored.
    assert_equal(len(issues), 15)
    expect_issue(
        issues, 0, "/World/Bad", "physics:axis", "error", "unknown_axis"
    )
    expect_issue(
        issues,
        1,
        "/World/Bad",
        "physics:body0",
        "error",
        "missing_joint_target",
    )
    expect_issue(
        issues,
        2,
        "/World/Bad",
        "physics:localRot1",
        "warning",
        "zero_quaternion",
    )
    expect_issue(
        issues,
        3,
        "/World/Cone",
        "physics:coneAngle0Limit",
        "error",
        "one_sided_limit",
    )
    expect_issue(
        issues,
        4,
        "/World/Generic",
        "apiSchemas",
        "warning",
        "ignored_joint_api",
    )
    expect_issue(
        issues,
        5,
        "/World/OneSided",
        "apiSchemas",
        "warning",
        "ignored_joint_api",
    )
    expect_issue(
        issues,
        6,
        "/World/OneSided",
        "apiSchemas",
        "warning",
        "ignored_joint_api",
    )
    expect_issue(
        issues,
        7,
        "/World/OneSided",
        "drive:angular:physics:type",
        "error",
        "unknown_drive_type",
    )
    expect_issue(
        issues,
        8,
        "/World/OneSided",
        "physics:body0",
        "error",
        "multiple_joint_targets",
    )
    expect_issue(
        issues,
        9,
        "/World/OneSided",
        "physics:upperLimit",
        "error",
        "one_sided_limit",
    )
    expect_issue(
        issues,
        10,
        "/World/Parts/Ignored",
        "apiSchemas",
        "error",
        "ignored_material",
    )
    expect_issue(
        issues,
        11,
        "/World/Referenced/Escaping",
        "physics:body0",
        "error",
        "missing_joint_target",
    )
    expect_issue(
        issues,
        12,
        "/World/Referenced/Surviving",
        "physics:body0",
        "error",
        "missing_joint_target",
    )
    expect_issue(
        issues,
        13,
        "/World/Turned",
        "xformOp:orient",
        "warning",
        "zero_quaternion",
    )
    expect_issue(
        issues, 14, "/World/Turned/BadAxis", "axis", "error", "unknown_axis"
    )
    # Overlapping roots report once; excluded and unselected prims do not.
    var stage = Stage(filename)
    var selected = PhysicsSnapshot(
        stage,
        ["/World/Turned", "/World/Turned/GoodAxis"],
        ["/World/Turned/BadAxis"],
        check_issues=True,
    )
    assert_equal(len(selected.issues()), 1)
    assert_equal(selected.issues()[0].path, String("/World/Turned"))
    assert_equal(len(retained(clean).issues()), 0)
    # Colliders inherit their material without applying the binding API.
    var inherited = retained(chain).issues()
    assert_equal(len(inherited), 3)
    expect_issue(
        inherited,
        0,
        "/World/Arm0/Collider",
        "apiSchemas",
        "error",
        "ignored_material",
    )
    # An unchecked snapshot must not look like a clean one.
    var rejected = False
    try:
        _ = PhysicsSnapshot(stage).issues()
    except e:
        rejected = True
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    assert_true(rejected)


def expect_dependency(
    items: List[LayerDependency],
    kind: String,
    path: String,
    identifier_suffix: String,
    resolved: Bool,
) raises:
    var found = 0
    for item in items:
        if item.kind == kind and item.path == path:
            found += 1
            assert_equal(item.resolved.byte_length() > 0, resolved, path)
            if identifier_suffix.byte_length():
                assert_true(item.identifier.endswith(identifier_suffix), path)
            else:
                assert_equal(item.identifier, String(""), path)
    assert_equal(found, 1, path)


def check_layer(filename: String, search: String) raises:
    var items = layer_dependencies(filename)
    for item in items:
        print(item.kind, item.path, item.identifier, item.resolved)
    assert_equal(len(items), 16)
    expect_dependency(
        items,
        "sublayer",
        "./missing_sublayer.usda",
        "/missing_sublayer.usda",
        False,
    )
    expect_dependency(items, "reference", "./asset.usda", "/asset.usda", True)
    expect_dependency(
        items, "reference", '`"./${NAME}.usda"`', "/asset.usda", True
    )
    # A failing expression stays visible without an identifier.
    expect_dependency(
        items, "reference", '`if(${NAME}, "./broken.usda")`', "", False
    )
    expect_dependency(
        items,
        "reference",
        "./missing_variant.usda",
        "/missing_variant.usda",
        False,
    )
    expect_dependency(
        items,
        "payload",
        "./missing_payload.usda",
        "/missing_payload.usda",
        False,
    )
    expect_dependency(
        items,
        "asset",
        "./missing_texture.png",
        "/missing_texture.png",
        False,
    )
    expect_dependency(
        items, "asset", "./missing_frame.png", "/missing_frame.png", False
    )
    expect_dependency(items, "asset", "./asset.usda", "/asset.usda", True)
    expect_dependency(items, "asset", "./composed.usda", "/composed.usda", True)
    expect_dependency(
        items,
        "asset",
        "./missing_preview.png",
        "/missing_preview.png",
        False,
    )
    expect_dependency(
        items, "clip_template", "./clip.###.usda", "/clip.###.usda", False
    )
    # Patterns in search path form are found next to the layer.
    expect_dependency(
        items, "clip_template", "walk.##.usda", "/walk.##.usda", False
    )
    expect_dependency(
        items,
        "clip_template",
        "tiles/clip.###.usda",
        "/tiles/clip.###.usda",
        False,
    )
    expect_dependency(
        items,
        "asset",
        "tiles/color.<UDIM>.png",
        "/tiles/color.<UDIM>.png",
        True,
    )
    expect_dependency(items, "asset", "searched.usda", "searched.usda", False)
    var context = ResolverContext([search])
    expect_dependency(
        layer_dependencies(filename, context),
        "asset",
        "searched.usda",
        "searched.usda",
        True,
    )
    for name in [String(""), String("does-not-exist.usda")]:
        var rejected = False
        try:
            _ = layer_dependencies(name)
        except error:
            rejected = True
            assert_true(
                error.kind == UsdErrorKind.invalid_argument
                or error.kind == UsdErrorKind.io
            )
        assert_true(rejected)


def main() raises:
    var folder = argv()[1]
    var search = argv()[2]
    check_schemas(Stage(folder + "/physics_issues.usda"))
    check_physics(
        folder + "/physics_issues.usda",
        folder + "/physics_chain.usda",
        folder + "/batched_scene.usda",
    )
    check_layer(folder + "/layer_dependencies.usda", search)
    print("PASS authored schemas, physics issues and layer dependencies")
