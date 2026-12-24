"""Compare the robot example with the same robot authored through the SDK."""

import subprocess

from pxr import Gf, Sdf, Usd, UsdGeom, UsdPhysics, UsdShade


def reference(path):
    """Author the scene of examples/robot_scene.mojo with the SDK's own classes."""
    stage = Usd.Stage.CreateNew(str(path))
    UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.z)
    UsdGeom.SetStageMetersPerUnit(stage, 1)
    stage.SetStartTimeCode(0)
    stage.SetEndTimeCode(48)
    stage.SetTimeCodesPerSecond(24)
    stage.SetFramesPerSecond(24)
    UsdPhysics.Scene.Define(stage, "/Physics")
    stage.SetDefaultPrim(UsdGeom.Xform.Define(stage, "/Robot").GetPrim())
    grip = UsdShade.Material.Define(stage, "/Robot/Grip")
    friction = UsdPhysics.MaterialAPI.Apply(grip.GetPrim())
    friction.CreateStaticFrictionAttr(0.9)
    friction.CreateDynamicFrictionAttr(0.8)

    def place(xform, z):
        op = xform.AddTransformOp(opSuffix="usd_mojo")
        op.Set(Gf.Matrix4d().SetTranslate((0, 0, z)))

    for name, z, length, mass in (
        ("Base", 0, 0.2, 5), ("Arm", 0.2, 0.4, 2), ("Hand", 0.6, 0.1, 0.5)
    ):
        link = UsdGeom.Xform.Define(stage, f"/Robot/{name}")
        place(link, z)
        UsdPhysics.RigidBodyAPI.Apply(link.GetPrim())
        properties = UsdPhysics.MassAPI.Apply(link.GetPrim())
        properties.CreateMassAttr(mass)
        properties.CreateCenterOfMassAttr((0, 0, length / 2))
        properties.CreateDiagonalInertiaAttr((mass / 10, mass / 10, mass / 50))
        shape = UsdGeom.Capsule.Define(stage, f"/Robot/{name}/Collider")
        place(shape, length / 2)
        shape.CreateRadiusAttr(0.05)
        shape.CreateHeightAttr(length)
        UsdPhysics.CollisionAPI.Apply(shape.GetPrim())
        binding = UsdShade.MaterialBindingAPI.Apply(shape.GetPrim())
        binding.Bind(grip, UsdShade.Tokens.fallbackStrength, "physics")

    def connect(joint, body0, body1, z):
        if body0:
            joint.CreateBody0Rel().SetTargets([body0])
        joint.CreateBody1Rel().SetTargets([body1])
        joint.CreateLocalPos0Attr((0, 0, z))
        joint.CreateLocalRot0Attr(Gf.Quatf(1))

    def drive(joint, name, stiffness):
        result = UsdPhysics.DriveAPI.Apply(joint.GetPrim(), name)
        result.CreateTypeAttr("acceleration")
        result.CreateStiffnessAttr(stiffness)
        result.CreateDampingAttr(stiffness / 10)
        result.CreateMaxForceAttr(80)
        return result

    mount = UsdPhysics.FixedJoint.Define(stage, "/Robot/Mount")
    connect(mount, None, "/Robot/Base", 0)
    UsdPhysics.ArticulationRootAPI.Apply(mount.GetPrim())
    mount.GetPrim().AddAppliedSchema("PhysxArticulationAPI")
    mount.GetPrim().CreateAttribute(
        "physxArticulation:solverPositionIterationCount", Sdf.ValueTypeNames.Int, False
    ).Set(16)

    elbow = UsdPhysics.RevoluteJoint.Define(stage, "/Robot/Elbow")
    connect(elbow, "/Robot/Base", "/Robot/Arm", 0.2)
    elbow.CreateAxisAttr("Y")
    elbow.CreateLowerLimitAttr(-90)
    elbow.CreateUpperLimitAttr(120)
    target = drive(elbow, "angular", 400).CreateTargetPositionAttr()
    for i in range(3):
        target.Set(30 * i, 24 * i)

    slide = UsdPhysics.PrismaticJoint.Define(stage, "/Robot/Slide")
    connect(slide, "/Robot/Arm", "/Robot/Hand", 0.4)
    slide.CreateAxisAttr("Z")
    slide.CreateLowerLimitAttr(0)
    slide.CreateUpperLimitAttr(0.15)
    drive(slide, "linear", 900)
    stage.GetRootLayer().Save()


def fields(path):
    """Collect every authored field of every spec, including the custom flag."""
    layer = Sdf.Layer.FindOrOpen(str(path))
    result = {}

    def visit(spec_path):
        # Relationship targets are visited too, but compared as target lists.
        if spec_path.IsTargetPath():
            return
        spec = layer.GetObjectAtPath(spec_path)
        for key in spec.ListInfoKeys():
            # Target lists have no equality in Python; their text is compared below.
            if key != "targetPaths":
                result[str(spec_path), key] = spec.GetInfo(key)
        if spec_path.IsPropertyPath():
            result[str(spec_path), "samples"] = {
                time: layer.QueryTimeSample(spec_path, time)
                for time in layer.ListTimeSamplesForPath(spec_path)
            }
            if isinstance(spec, Sdf.RelationshipSpec):
                result[str(spec_path), "targets"] = str(spec.targetPathList)

    layer.Traverse("/", visit)
    return result


def check(directory, compile_consumer, root, imports):
    binary = directory / "robot-scene"
    compile_consumer(root / "examples/robot_scene.mojo", binary, imports)
    authored, expected = directory / "robot.usda", directory / "robot-reference.usda"
    output = subprocess.check_output([str(binary), str(authored)], text=True)
    reference(expected)
    actual, wanted = fields(authored), fields(expected)
    differences = {
        key: (actual.get(key), wanted.get(key))
        for key in actual.keys() | wanted.keys()
        if actual.get(key) != wanted.get(key)
    }
    assert not differences, differences
    # Time code 36 lies halfway between the keyframes at 30 and 60 degrees.
    assert "ISSUE" not in output, output
    assert "JOINT /Robot/Elbow Y -90.0 120.0 45.0" in output, output
    assert "ITERATIONS 16" in output, output
    stage = Usd.Stage.Open(str(authored))
    for line in output.splitlines():
        if line.startswith("BODY "):
            _, path, mass, _ = line.split()
            assert float(mass) == UsdPhysics.MassAPI(stage.GetPrimAtPath(path)).GetMassAttr().Get()
    return {"status": "passed", "authored_fields": len(wanted)}
