# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Layer, namespace, clip, mask and plugin operations keep their documented effect."""
from std.sys import argv
from std.testing import assert_equal, assert_true
from usd_mojo import (
    AttributeEdit,
    EditTarget,
    Layer,
    LocalMatrixEdit,
    Metadata,
    NamespaceEditor,
    SchemaSnapshot,
    Spline,
    SplineKnot,
    Stage,
    TimeCode,
    UsdErrorKind,
    Value,
    block_value_at,
    clear_attribute_values,
    clear_clip_set,
    clear_layer_field,
    clip_sets,
    composition_arcs,
    expand_population_mask,
    population_mask,
    read_primvar,
    register_plugins,
    save_layers,
    set_clip_set,
    set_connections,
    set_layer_field,
    set_local_matrices,
    set_metadata,
    set_values,
    validate_stage,
)


def check_values(directory: String) raises:
    var stage = Stage(directory + "/values.usda", create=True)
    stage.define_prim("/World", "Xform")
    assert_equal(stage.default_prim(), "")
    stage.set_default_prim("/World")
    assert_equal(stage.default_prim(), "/World")
    stage.set_float("/World", "gain", 1, TimeCode.at(0))
    stage.set_float("/World", "gain", 3, TimeCode.at(2))
    assert_equal(stage.read_float("/World", "gain", TimeCode.at(1)), 2)
    # A block hides the value from its time code on; earlier values remain.
    block_value_at(stage, "/World", "gain", TimeCode.at(1))
    assert_equal(stage.read_float("/World", "gain", TimeCode.at(0)), 1)
    assert_equal(stage.read_float("/World", "gain", TimeCode.at(2)), 3)
    var blocked = False
    try:
        _ = stage.read_float("/World", "gain", TimeCode.at(1))
    except e:
        blocked = True
        assert_equal(e.kind, UsdErrorKind.not_found)
    assert_true(blocked)
    # Relationships and connections of a prim without a dedicated reader.
    stage.define_prim("/World/Other", "Xform")
    stage.set_float("/World/Other", "gain", 5)
    stage.add_relationship_target("/World", "watch", "/World/Other")
    set_connections(stage, "/World", "gain", ["/World/Other.gain"])
    var schema = SchemaSnapshot(stage, "/World")
    assert_true("watch" in schema.relationships())
    assert_equal(schema.targets("watch"), ["/World/Other"])
    assert_equal(schema.connections("gain"), ["/World/Other.gain"])


def check_interpolation(directory: String) raises:
    var content = Layer(directory + "/interpolation.usda", create=True)
    content.replace_content(
        '#usda 1.0\ndef Mesh "M" {\n float[] primvars:a = [1] (interpolation ='
        ' "constant")\n float[] primvars:b = [1]\n}\n'
    )
    content.save()
    var stage = Stage(directory + "/interpolation.usda")
    assert_equal(stage.interpolation("/M", "primvars:a"), "constant")
    assert_equal(stage.interpolation("/M", "primvars:b"), "")


def check_layers(directory: String) raises:
    var scratch = Layer.anonymous()
    assert_true(scratch.is_anonymous())
    assert_equal(scratch.real_path(), "")
    var weak_file = directory + "/weak-layer.usda"
    var weak = Layer(weak_file, create=True)
    weak.replace_content(
        '#usda 1.0\ndef Xform "World" (kind = "component") {\n def Xform "Old"'
        " {}\n}\n"
    )
    weak.save()
    assert_true(weak.real_path().endswith("/weak-layer.usda"))
    var fields = weak.field_names("/World")
    assert_true("kind" in fields and "specifier" in fields)
    var stage = Stage(directory + "/strong-layer.usda", create=True)
    stage.add_sublayer("weak-layer.usda")
    stage.save()
    # Stage.save writes only the root layer, save_layers every changed layer.
    var root = EditTarget(stage)
    var target = EditTarget(stage, weak)
    target.apply(stage)
    stage.set_float("/World", "gain", 4)
    root.apply(stage)
    stage.set_float("/World", "bias", 2)
    stage.save()
    assert_true(weak.dirty())
    save_layers(stage)
    assert_true(not weak.dirty())
    var session = Layer(stage, session=True)
    var session_target = EditTarget(stage, session)
    session_target.apply(stage)
    stage.set_float("/World", "temporary", 1)
    root.apply(stage)
    save_layers(stage)
    # Deletion needs an edit target that owns the prim.
    target.apply(stage)
    var editor = NamespaceEditor(stage)
    editor.delete_prim("/World/Old")
    assert_equal(len(editor.check().errors), 0)
    assert_true("/World/Old" in stage.prim_paths())
    editor.apply()
    assert_true("/World/Old" not in stage.prim_paths())
    assert_true("/World" in stage.prim_paths())


def check_saved_layers(directory: String) raises:
    var weak = Stage(directory + "/weak-layer.usda")
    assert_equal(weak.read_float("/World", "gain"), 4)
    assert_true(not weak.has_attribute("/World", "bias"))
    var strong = Stage(directory + "/strong-layer.usda")
    assert_equal(strong.read_float("/World", "bias"), 2)
    assert_true(not strong.has_attribute("/World", "temporary"))


def check_clips(directory: String) raises:
    var stage = Stage(directory + "/clips.usda", create=True)
    stage.define_prim("/Model", "Xform")
    var definition = Metadata()
    definition.set(
        "primPath", Metadata(Value.text("string", [String("/Animated")]))
    )
    set_clip_set(stage, "/Model", definition, "walk")
    set_clip_set(stage, "/Model", definition, "run")
    assert_equal(len(clip_sets(stage, "/Model")), 2)
    clear_clip_set(stage, "/Model", "walk")
    assert_equal(clip_sets(stage, "/Model"), ["run"])


def check_mask(directory: String) raises:
    var full = Stage(directory + "/mask.usda", create=True)
    for path in [String("/Used"), String("/Unused"), String("/Selected")]:
        full.define_prim(path, "Xform")
    full.add_relationship_target("/Selected", "needs", "/Used")
    full.save()
    var stage = Stage(directory + "/mask.usda", ["/Selected"])
    assert_equal(stage.prim_paths(), ["/Selected"])
    expand_population_mask(stage)
    assert_equal(len(population_mask(stage)), 2)
    assert_true("/Used" in stage.prim_paths())
    assert_true("/Unused" not in stage.prim_paths())


def check_plugin(directory: String) raises:
    """A codeless schema plugin turns an unregistered name into a real schema."""
    assert_equal(register_plugins(directory + "/plugin"), ["usdMojoTest"])
    assert_equal(len(register_plugins(directory + "/plugin")), 0)
    var stage = Stage(directory + "/plugin.usda", create=True)
    stage.define_prim("/Body", "Xform")
    stage.apply_schema("/Body", "MojoTestAPI")
    assert_equal(stage.applied_schemas("/Body"), ["MojoTestAPI"])
    assert_equal(stage.read_float("/Body", "test:gain"), 2.5)


def check_schemas(directory: String) raises:
    var stage = Stage(directory + "/schemas.usda", create=True)
    stage.define_prim("/Body", "Xform")
    var rejected = 0
    for name in [String("PhysicsRigidBodyApi"), String("PhysxRigidBodyAPI")]:
        try:
            stage.apply_schema("/Body", name)
        except e:
            rejected += 1
            assert_equal(e.kind, UsdErrorKind.not_found)
            assert_true(name in String(e))
    assert_equal(rejected, 2)
    assert_equal(len(stage.applied_schemas("/Body")), 0)
    stage.apply_schema("/Body", "PhysxRigidBodyAPI", allow_unregistered=True)
    stage.apply_schema(
        "/Body", "PhysxLimitAPI", "linear", allow_unregistered=True
    )
    stage.apply_schema(
        "/Body", "PhysicsRigidBodyAPI", allow_unregistered=True
    )
    # Registered schemas stay validated, malformed names stay rejected.
    for name in [String("PhysicsDriveAPI"), String("Cube"), String("A:B")]:
        var failed = False
        try:
            stage.apply_schema("/Body", name, allow_unregistered=True)
        except e:
            failed = True
            assert_equal(e.kind, UsdErrorKind.invalid_argument)
        assert_true(failed, name)
    stage.save()
    var saved = Stage(directory + "/schemas.usda")
    var names = saved.applied_schemas("/Body")
    assert_equal(len(names), 3)
    assert_true("PhysxLimitAPI:linear" in names)
    assert_true(saved.has_schema("/Body", "PhysxRigidBodyAPI"))


def expect_mismatch(value: Value, accessor: Int) raises:
    var rejected = False
    try:
        if accessor == 0:
            _ = value.as_bool()
        elif accessor == 1:
            _ = value.as_int()
        elif accessor == 2:
            _ = value.as_float()
        else:
            _ = value.as_string()
    except e:
        rejected = True
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
        assert_true(value.type_name in String(e))
    assert_true(rejected, value.type_name)


def check_accessors(directory: String) raises:
    var stage = Stage(directory + "/accessors.usda", create=True)
    stage.define_prim("/P", "Xform")
    var scalars = [
        Value.unsigned("bool", [1]),
        Value.signed("int64", [Int64.MIN]),
        Value.unsigned("uint", [7]),
        Value.floating("half", [0.5]),
        Value.floating("double", [0.1]),
        Value.text("token", [String("a")]),
        Value.text("asset", [String("b.usda")]),
    ]
    var accessors = [0, 1, 1, 2, 2, 3, 3]
    for i in range(len(scalars)):
        var name = String("custom", i)
        stage.set_value("/P", name, scalars[i])
        var value = stage.read_value("/P", name)
        for accessor in range(4):
            if accessor != accessors[i]:
                expect_mismatch(value, accessor)
        if i == 0:
            assert_true(value.as_bool())
        elif i == 1:
            assert_equal(value.as_int(), Int(Int64.MIN))
        elif i == 2:
            assert_equal(value.as_int(), 7)
        elif i == 3:
            assert_equal(value.as_float(), 0.5)
        elif i == 4:
            assert_equal(value.as_float(), 0.1)
        elif i == 5:
            assert_equal(value.as_string(), "a")
        else:
            assert_equal(value.as_string(), "b.usda")
    # One array element or one vector is no scalar.
    expect_mismatch(Value.unsigned("bool[]", [1]), 0)
    expect_mismatch(Value.signed("int[]", [1]), 1)
    expect_mismatch(Value.floating("float[]", [1]), 2)
    expect_mismatch(Value.floating("float3", [1, 2, 3]), 2)
    expect_mismatch(Value.text("token[]", [String("a")]), 3)
    var overflow = False
    try:
        _ = Value.unsigned("uint64", [UInt64.MAX]).as_int()
    except e:
        overflow = True
        assert_equal(e.kind, UsdErrorKind.invalid_data)
    assert_true(overflow)


def check_sdk_agreement(directory: String) raises:
    """Cases in which a call once succeeded with a result unlike the SDK's."""
    var filename = directory + "/agreement.usda"
    var stage = Stage(filename, create=True)
    stage.define_prim("/World", "Xform")
    # Registered metadata is converted; anything else is rejected.
    set_metadata(
        stage,
        "documentation",
        Metadata(Value.text("token", ["important"])),
        path="/World",
    )
    set_metadata(
        stage, "metersPerUnit", Metadata(Value.floating("float", [0.5]))
    )
    assert_equal(stage.meters_per_unit(), 0.5)
    var rejected = 0
    var fraction = False
    try:
        set_metadata(
            stage, "metersPerUnit", Metadata(Value.text("string", ["wide"]))
        )
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.type_mismatch)
    # Integers must not lose their fraction.
    set_metadata(stage, "framePrecision", Metadata(Value.floating("double", [4])))
    try:
        set_metadata(
            stage, "framePrecision", Metadata(Value.floating("double", [2.7]))
        )
    except e:
        fraction = e.kind == UsdErrorKind.type_mismatch
    assert_true(fraction)
    # Micrometre scales keep their size and rotation.
    set_local_matrices(
        stage,
        [
            LocalMatrixEdit(
                "/World",
                [0, 1e-6, 0, 0, -1e-6, 0, 0, 0, 0, 0, 2e-6, 0, 1, 2, 3, 1],
                .default,
            )
        ],
    )
    var small = stage.transform("/World")
    assert_true(abs(small.scale.x - 1e-6) < 1e-15)
    assert_true(abs(small.scale.z - 2e-6) < 1e-15)
    assert_true(abs(small.rotation.w - 0.5**0.5) < 1e-9)
    assert_true(abs(small.rotation.z - 0.5**0.5) < 1e-9)
    # Rounding to 32 bits is no shear, but a visible angle is.
    var skews: List[Float64] = [3e-7, 1e-3]
    for i in range(len(skews)):
        set_local_matrices(
            stage,
            [
                LocalMatrixEdit(
                    "/World",
                    [1, skews[i], 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
                    .default,
                )
            ],
        )
        var accepted = True
        try:
            _ = stage.transform("/World")
        except e:
            rejected += 1
            accepted = False
            assert_equal(e.kind, UsdErrorKind.invalid_argument)
        assert_equal(accepted, i == 0)
    # Samples hide a spline of the same layer.
    stage.set_float("/World", "gain", 100, TimeCode.at(1))
    var curve = Spline()
    curve.set_knot(SplineKnot(0, 5, interpolation="linear"))
    try:
        curve.author(stage, "/World", "gain")
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    clear_attribute_values(stage, "/World", "gain")
    curve.author(stage, "/World", "gain")
    assert_equal(stage.read_float("/World", "gain", TimeCode.at(9)), 5)
    try:
        stage.define_prim("/", "Xform")
    except e:
        rejected += 1
        assert_equal(e.kind, UsdErrorKind.invalid_argument)
    assert_equal(rejected, 4)
    stage.save()
    var saved = Layer(filename)
    assert_true('doc = "important"' in saved.content())
    # Only layers with an opinion about the prim are listed.
    assert_equal(len(composition_arcs(stage, "/World")), 1)

    var content = Layer(directory + "/vendor.usda", create=True)
    content.replace_content(
        "#usda 1.0\n"
        'def Xform "World" (\n    foo = "bar"\n'
        '    prepend apiSchemas = ["PhysicsRigidBodyAPI", "PhysicsMassAPI"]\n)\n'
        "{\n    float physics:mass = None\n"
        '    uniform token[] xformOpOrder = ["xformOp:bogus"]\n'
        '    def Mesh "Broken"\n    {\n'
        "        point3f[] points = [(0, 0, 0)]\n"
        "        int[] faceVertexCounts = [3]\n"
        "        int[] faceVertexIndices = [0, 1, 2]\n    }\n"
        '    def Mesh "Flat"\n    {\n'
        "        texCoord2f[] primvars:st = [(0, 0), (1, 1)]\n"
        "        int[] primvars:st:indices = None\n    }\n}\n"
    )
    assert_true("foo" in content.field_names("/World"))
    assert_true("primChildren" not in content.field_names("/World"))
    _ = Metadata(content, "foo", path="/World")
    set_layer_field(content, "metersPerUnit", Metadata(Value.floating("float", [0.25])))
    set_layer_field(content, "bar", Metadata(Value.text("string", ["baz"])), path="/World")
    assert_true("bar" in content.field_names("/World"))
    clear_layer_field(content, "bar", path="/World")
    assert_true("bar" not in content.field_names("/World"))
    var field_rejected = 0
    try:
        set_layer_field(content, "metersPerUnit", Metadata(Value.text("string", ["wide"])))
    except e:
        if e.kind == UsdErrorKind.type_mismatch:
            field_rejected += 1
    try:
        set_layer_field(content, "framePrecision", Metadata(Value.floating("double", [2.7])))
    except e:
        if e.kind == UsdErrorKind.type_mismatch:
            field_rejected += 1
    try:
        set_layer_field(content, "primChildren", Metadata(Value.text("token[]", ["X"])), path="/World")
    except e:
        if e.kind == UsdErrorKind.invalid_argument:
            field_rejected += 1
    assert_equal(field_rejected, 3)
    content.save()
    var vendor = Stage(directory + "/vendor.usda")
    vendor.set_float("/World", "material:bindingCustom", 1.0)
    assert_true("custom double material:bindingCustom" in Layer(vendor).content())
    assert_equal(len(read_primvar(vendor, "/World/Flat", "st").indices), 0)
    # Paths inside a value are mapped through a reference like any other path.
    var part = Layer(directory + "/part.usda", create=True)
    part.replace_content('#usda 1.0\ndef "Part"\n{\n    def "Child" {}\n}\n')
    part.save()
    var whole = Stage(directory + "/whole.usda", create=True)
    whole.define_prim("/World")
    whole.add_reference("/World", "part.usda", "/Part")
    EditTarget(whole, part, reference_prim="/World").apply(whole)
    var pattern = Value.text("pathExpression", ["/World/Child//*"])
    set_values(whole, [AttributeEdit("/World", "chosen", pattern.copy(), .default)])
    assert_true("/Part/Child//*" in part.content())
    assert_equal(whole.read_value("/World", "chosen").texts, pattern.texts)
    # A failing SDK validator must not hide the findings of the others.
    var report = validate_stage(vendor)
    var codes = List[String]()
    for issue in report.issues:
        codes.append(issue.identifier)
        assert_true(not issue.identifier.startswith("usd_mojo:MassValues"))
    assert_true("usd_mojo:SdkError" in codes)
    var broken = False
    for issue in report.issues:
        broken = broken or issue.identifier.startswith("usd_mojo:MeshTopology")
    assert_true(broken)


def main() raises:
    var directory = String(argv()[1])
    # The SDK reads schema plugins once, before the first stage is composed.
    check_plugin(directory)
    check_values(directory)
    check_interpolation(directory)
    check_layers(directory)
    check_clips(directory)
    check_mask(directory)
    check_schemas(directory)
    check_accessors(directory)
    check_sdk_agreement(directory)
    print("PASS blocks, layers, namespace deletion, clips, masks, schemas and values")
