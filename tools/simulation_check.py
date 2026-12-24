"""Check written simulation state and render products against independent SDK reads."""

import itertools
import subprocess

from pxr import Gf, Sdf, Usd, UsdGeom, UsdLux, UsdPhysics, UsdRender
from state_sequences import check as check_sequences

POLICIES = (
    "expandAperture",
    "cropAperture",
    "adjustApertureWidth",
    "adjustApertureHeight",
    "adjustPixelAspectRatio",
)


def author_products(path):
    """Every policy with wide and tall images; settings list all of them."""
    stage = Usd.Stage.CreateNew(str(path))
    camera = UsdGeom.Camera.Define(stage, "/Eye")
    camera.CreateHorizontalApertureAttr(24)
    camera.CreateVerticalApertureAttr(16)
    settings = UsdRender.Settings.Define(stage, "/Render/Settings")
    targets = []
    for policy, size, pixel in itertools.product(
        POLICIES, ((640, 480), (1920, 400), (300, 900), (0, 10)), (1.0, 1.5)
    ):
        product = UsdRender.Product.Define(stage, f"/Render/P{len(targets)}")
        product.CreateAspectRatioConformPolicyAttr(policy)
        product.CreateResolutionAttr(Gf.Vec2i(*size))
        product.CreatePixelAspectRatioAttr(pixel)
        product.CreateDataWindowNDCAttr(Gf.Vec4f(0.1, 0.2, 0.8, 0.9))
        product.CreateInstantaneousShutterAttr(len(targets) % 3 == 0)
        product.CreateDisableMotionBlurAttr(len(targets) % 4 == 0)
        product.CreateDisableDepthOfFieldAttr(len(targets) % 5 == 0)
        product.CreateCameraRel().SetTargets([camera.GetPath()])
        targets.append(product.GetPath())
    settings.CreateProductsRel().SetTargets(targets)
    stage.Save()
    return len(targets)


def matrix(rotation, position):
    result = Gf.Matrix4d(1)
    result.SetRotateOnly(rotation)
    result.SetTranslateOnly(position)
    return result


def close(a, b, limit=1e-5):
    return all(abs(a[r][c] - b[r][c]) <= limit for r in range(4) for c in range(4))


def check_recording(path):
    """Between samples the bodies must move on a line and turn at constant speed."""
    stage = Usd.Stage.Open(str(path))
    turn = Gf.Rotation(Gf.Vec3d(0, 0, 1), 90).GetQuat()
    tilt = Gf.Rotation(Gf.Vec3d(1, 0, 0), 90).GetQuat()
    scale = Gf.Matrix4d(1).SetScale(Gf.Vec3d(2, 4, 6))
    checked = 0
    for half_step in range(21):
        t = half_step / 2
        blend = min(max(t - 4, 0), 1)
        cache = UsdGeom.XformCache(t)
        one = Gf.Quatd(1)
        load = matrix(Gf.Slerp(blend, one, turn), Gf.Vec3d(1, t, 0))
        base = scale * matrix(Gf.Slerp(blend, one, tilt), Gf.Vec3d(t, 0, 2))
        for name, wanted in (("Cart/Load", load), ("Rig/Base", base)):
            actual = cache.GetLocalToWorldTransform(stage.GetPrimAtPath(f"/World/{name}"))
            assert close(actual, wanted), (name, t, actual, wanted)
            checked += 1
    # The earlier operations are still in the file.
    old = stage.GetPrimAtPath("/World/Rig/Base").GetAttribute("xformOp:scale")
    assert old.Get() == Gf.Vec3d(1, 2, 3)
    return checked


def check_example(work, compile_consumer, root, packages):
    """Run the whole loop: read, simulate, record in a layer, reset, open again."""
    scene, record = work / "falling.usda", work / "record.usda"
    stage = Usd.Stage.CreateNew(str(scene))
    UsdGeom.SetStageMetersPerUnit(stage, 0.01)
    UsdGeom.SetStageUpAxis(stage, "Z")
    stage.SetTimeCodesPerSecond(60)
    UsdPhysics.Scene.Define(stage, "/World/Scene")
    heights = (200, 350, 500)
    for i, height in enumerate(heights):
        ball = UsdGeom.Sphere.Define(stage, f"/World/Ball{i}")
        ball.CreateRadiusAttr(10)
        ball.AddTranslateOp().Set(Gf.Vec3d(50 * i, 0, height))
        for api in (UsdPhysics.RigidBodyAPI, UsdPhysics.CollisionAPI, UsdPhysics.MassAPI):
            api.Apply(ball.GetPrim())
        UsdPhysics.RigidBodyAPI(ball).CreateVelocityAttr(Gf.Vec3f(0, 30, 0))
    stage.Save()
    before = scene.read_bytes()
    binary = work / "simulate"
    compile_consumer(root / "examples/simulate.mojo", binary, packages)
    subprocess.run([str(binary), str(scene), str(record), "120"], check=True)
    assert scene.read_bytes() == before, "The example changed its scene"
    played = Usd.Stage.Open(str(record))
    assert played.GetStartTimeCode() == 0 and played.GetEndTimeCode() == 120
    for i, height in enumerate(heights):
        ball = played.GetPrimAtPath(f"/World/Ball{i}")
        speed = ball.GetAttribute("physics:velocity")
        for frame in range(121):
            x, y, z = UsdGeom.XformCache(frame).GetLocalToWorldTransform(ball).ExtractTranslation()
            # Semi-implicit Euler with 981 units/s^2, until the ball reaches the ground.
            fall = height - 981 * frame * (frame + 1) / 2 / 3600
            assert abs(x - 50 * i) < 1e-4 and abs(y - frame / 2) < 1e-3
            assert abs(z - max(fall, 10)) < 1e-2, (i, frame, z, fall)
            assert (speed.Get(frame)[2] == 0) == (frame == 0 or fall <= 10), (i, frame)
        # The recording leaves the initial state for the next run.
        start = UsdGeom.XformCache().GetLocalToWorldTransform(ball).ExtractTranslation()
        assert start == Gf.Vec3d(50 * i, 0, height) and speed.Get() == Gf.Vec3f(0, 30, 0)


def check(directory, compile_consumer, root, packages):
    work = directory / "simulation"
    work.mkdir()
    fixture = root / "tests/fixtures/simulation.usda"
    products = author_products(work / "products.usda")
    binary = work / "simulation-state"
    compile_consumer(root / "tests/integration/simulation_state.mojo", binary, packages)
    output = subprocess.check_output([str(binary), str(fixture), str(work)], text=True)
    checked = check_recording(work / "poses.usda")

    columns = Usd.Stage.Open(str(work / "columns.usda"))
    state = columns.GetPrimAtPath("/World/Joints/Second").GetAttribute(
        "state:angular:physics:position"
    )
    assert state.GetTypeName() == Sdf.ValueTypeNames.Float
    assert state.GetTimeSamples() == [0, 1, 2] and state.Get(1.5) == 15 and state.Get() == 4

    instances = Usd.Stage.Open(str(work / "instances.usda"))
    crates = UsdGeom.PointInstancer(instances.GetPrimAtPath("/World/Field/Crates"))
    outer = UsdGeom.XformCache(1).GetLocalToWorldTransform(crates.GetPrim())
    placed = crates.ComputeInstanceTransformsAtTime(
        1, 1, crates.IncludeProtoXform, crates.IgnoreMask
    )
    for instance, position in ((0, (1, 2, 3)), (2, (4, 5, 6))):
        world = placed[instance] * outer
        assert Gf.IsClose(world.ExtractTranslation(), Gf.Vec3d(*position), 1e-4)
    # An instance without a row keeps its pose.
    assert crates.GetPositionsAttr().Get(1)[3] == Gf.Vec3f(7, 7, 7)

    light = next(x.split()[1:] for x in output.splitlines() if x.startswith("LIGHT "))
    wanted = UsdLux.BlackbodyTemperatureAsRgb(3000) * 50000
    assert all(abs(float(a) - b) < 1e-2 for a, b in zip(light, wanted, strict=True))
    check_example(work, compile_consumer, root, packages)
    return {
        "status": "passed",
        "sequences": check_sequences(work, compile_consumer, root, packages),
        "render_products": products,
        "recorded_poses": checked,
    }
