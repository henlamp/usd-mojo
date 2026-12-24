"""Random orders of state writes, layer resets and target changes against a model.

Single calls were correct when sequences of them still lost poses, so this check
generates scenes and scripts, tracks what every layer must hold and compares each
composed result. Instancers are compared with transforms computed by the SDK.
"""

import math
import random
import subprocess
from concurrent.futures import ThreadPoolExecutor

from pxr import Gf, Sdf, Usd, UsdGeom, UsdPhysics

SESSION, ROOT, SUB = range(3)
OFFSET = 7.0


def rotation(rng):
    q = Gf.Quatd(*(rng.gauss(0, 1) for _ in range(4)))
    return q.GetNormalized()


def matrix(q, t, scale=(1, 1, 1)):
    turn = Gf.Matrix4d(1).SetRotate(q)
    move = Gf.Matrix4d(1).SetTranslate(Gf.Vec3d(*t))
    return Gf.Matrix4d(1).SetScale(Gf.Vec3d(*scale)) * turn * move


def rigid(m):
    q = Gf.Transform(m).GetRotation().GetQuat().GetNormalized()
    return matrix(q, m.ExtractTranslation())


def difference(a, b):
    size = max(1.0, *(abs(a[r][c]) for r in range(4) for c in range(4)))
    return max(abs(a[r][c] - b[r][c]) for r in range(4) for c in range(4)) / size


def tree(rng, path):
    """A random hierarchy with scales, moving ancestors and reset stacks."""
    base = path.with_suffix(".base.usda")
    # The scene is weaker than every layer that receives poses.
    root = Sdf.Layer.CreateNew(str(path))
    for name in (path.with_suffix(".sub.usda"), base):
        layer = Sdf.Layer.CreateNew(str(name))
        layer.Save()
        root.subLayerPaths.append(layer.identifier)
    root.subLayerOffsets[0] = Sdf.LayerOffset(OFFSET, 1)
    root.Save()
    stage = Usd.Stage.Open(str(base))
    paths = ["/World"]
    UsdGeom.Xform.Define(stage, "/World")
    for i in range(rng.randint(3, 9)):
        name = f"{rng.choice(paths)}/P{i}"
        paths.append(name)
        prim = UsdGeom.Xform.Define(stage, name)
        move = prim.AddTranslateOp()
        move.Set(Gf.Vec3d(*(rng.uniform(-5, 5) for _ in range(3))))
        if rng.random() < 0.3:
            for t in (0, 40):
                move.Set(Gf.Vec3d(*(rng.uniform(-5, 5) for _ in range(3))), t)
        if rng.random() < 0.7:
            prim.AddOrientOp(UsdGeom.XformOp.PrecisionDouble).Set(rotation(rng))
        if rng.random() < 0.4:
            s = [rng.uniform(0.3, 3) for _ in range(3)]
            prim.AddScaleOp(UsdGeom.XformOp.PrecisionDouble).Set(
                Gf.Vec3d(*(s if rng.random() < 0.5 else s[:1] * 3))
            )
        if rng.random() < 0.15:
            prim.SetResetXformStack(True)
    stage.Save()
    return paths[1:]


class Model:
    """Poses per layer; the strongest layer with a value wins, as in USD."""

    def __init__(self, stage, bodies):
        self.bodies = bodies
        cache = UsdGeom.XformCache()
        self.original = [cache.GetLocalToWorldTransform(stage.GetPrimAtPath(b)) for b in bodies]
        self.default = [None] * 3
        self.samples = [{} for _ in range(3)]
        self.target = ROOT
        self.bound = None

    def filled(self, layer):
        return self.default[layer] is not None or bool(self.samples[layer])

    def hidden(self, layer):
        return any(self.filled(i) for i in range(layer))

    def write(self, time, poses):
        if time is not None:
            # A recording also keeps the default pose in its own layer.
            if self.default[self.target] is None:
                self.default[self.target] = self.expected(None) or [
                    rigid(m) for m in self.original
                ]
            self.samples[self.target][time] = poses
        else:
            self.default[self.target] = poses

    def expected(self, time):
        if time is None:
            return next((d for d in self.default if d is not None), None)
        for i in range(3):
            if self.filled(i):
                return self.samples[i].get(time) if self.samples[i] else None
        return None


def run_sequence(binary, directory, seed):
    rng = random.Random(seed)
    path = directory / f"tree-{seed}.usda"
    paths = tree(rng, path)
    bodies = rng.sample(paths, rng.randint(1, len(paths)))
    stage = Usd.Stage.Open(str(path))
    root_copy, empty = directory / f"tree-{seed}.root", directory / "empty.layer"
    root_copy.write_text(stage.GetRootLayer().ExportToString())
    model = Model(stage, bodies)
    residual = [m * rigid(m).GetInverse() for m in model.original]
    script = [f"bodies {' '.join(bodies)}", "target 1", "writer default"]
    wanted = []

    def check(time):
        poses = model.expected(time)
        if poses is None and time is None:
            poses = [rigid(m) for m in model.original]
        if poses is not None:
            script.append(f"read {'default' if time is None else time}")
            wanted.append(("READ", time, [k * m for k, m in zip(residual, poses, strict=True)]))

    def empty_layer(layer):
        script.append(f"content {layer} {root_copy if layer == ROOT else empty}")
        model.default[layer], model.samples[layer] = None, {}
        model.bound = None if layer == model.target else model.bound

    for _ in range(40):
        action = rng.random()
        if action < 0.12:
            model.target = rng.randrange(3)
            model.bound = None
            script.append(f"target {model.target}")
        elif action < 0.24:
            empty_layer(rng.randrange(3))
        elif action < 0.32:
            script.append("writer default")
            model.bound = None
        else:
            time = None if rng.random() < 0.4 else float(rng.randrange(6) * 5)
            quats = [rotation(rng) for _ in bodies]
            spots = [[rng.uniform(-9, 9) for _ in range(3)] for _ in bodies]
            far = 1e5 if rng.random() < 0.1 else 0
            spots = [[x + far, y, z] for x, y, z in spots]
            script.append(
                f"write {'default' if time is None else time} "
                + " ".join(repr(x) for s in spots for x in s)
                + " "
                + " ".join(repr(x) for q in quats for x in (q.GetReal(), *q.GetImaginary()))
            )
            hidden = model.hidden(model.target)
            # A writer reports hidden poses when it binds, not at every step.
            state = "any" if hidden and model.bound == model.target else hidden
            wanted.append(("WRITE", state))
            if hidden:
                # What a rejected write leaves in its hidden layer is not defined.
                empty_layer(model.target)
            else:
                model.write(time, [matrix(q, s) for q, s in zip(quats, spots, strict=True)])
                model.bound = model.target
        check(None)
        for time in sorted({t for s in model.samples for t in s}):
            check(time)
    program = directory / f"tree-{seed}.script"
    program.write_text("\n".join(script) + "\n")
    result = subprocess.run(
        [str(binary), "sequence", str(path), str(program)],
        capture_output=True, text=True, timeout=60,
    )
    assert result.returncode == 0, (seed, result.stderr[-600:])
    lines = [x for x in result.stdout.splitlines() if x.startswith(("READ", "WRITE"))]
    assert len(lines) == len(wanted), (seed, len(lines), len(wanted))
    compared = 0
    for line, want in zip(lines, wanted, strict=True):
        kind, *values = line.split()
        assert kind == want[0], (seed, line[:80], want[:2])
        if kind == "WRITE":
            assert want[1] == "any" or (values[0] == "raised") == want[1], (seed, compared, line)
            continue
        for i, reference in enumerate(want[2]):
            actual = Gf.Matrix4d(*map(float, values[16 * i : 16 * i + 16]))
            error = difference(reference, actual)
            assert error < 1e-6, (seed, bodies[i], want[1], error, reference, actual)
            compared += 1
    return compared


def random_instancer(rng, path):
    stage = Usd.Stage.CreateNew(str(path))
    stage.SetTimeCodesPerSecond(1)
    world = UsdGeom.Xform.Define(stage, "/World")
    world.AddTranslateOp().Set(Gf.Vec3d(*(rng.uniform(-9, 9) for _ in range(3))))
    world.AddOrientOp(UsdGeom.XformOp.PrecisionDouble).Set(rotation(rng))
    world.AddScaleOp(UsdGeom.XformOp.PrecisionDouble).Set(Gf.Vec3d(rng.choice([1, 0.01, 2])))
    many = UsdGeom.PointInstancer.Define(stage, "/World/Many")
    prototypes = []
    for k in range(rng.randint(1, 4)):
        root = f"/World/Many/Protos/K{k}"
        prototypes.append(root)
        shape = rng.random() < 0.3
        top = UsdGeom.Cube.Define(stage, root) if shape else UsdGeom.Xform.Define(stage, root)
        if rng.random() < 0.7:
            top.AddTranslateOp().Set(Gf.Vec3d(*(rng.uniform(-2, 2) for _ in range(3))))
            top.AddOrientOp(UsdGeom.XformOp.PrecisionDouble).Set(rotation(rng))
        if shape:
            UsdPhysics.CollisionAPI.Apply(top.GetPrim())
            continue
        body = UsdGeom.Xform.Define(stage, root + "/Body")
        body.AddTranslateOp().Set(Gf.Vec3d(*(rng.uniform(-2, 2) for _ in range(3))))
        body.AddOrientOp(UsdGeom.XformOp.PrecisionDouble).Set(rotation(rng))
        UsdPhysics.RigidBodyAPI.Apply(body.GetPrim())
        cube = UsdGeom.Cube.Define(stage, root + "/Body/Shape")
        UsdPhysics.CollisionAPI.Apply(cube.GetPrim())
        if rng.random() < 0.3:
            loose = UsdGeom.Sphere.Define(stage, root + "/Static")
            loose.AddTranslateOp().Set(Gf.Vec3d(0, 0, 3))
            UsdPhysics.CollisionAPI.Apply(loose.GetPrim())
    count = rng.randint(1, 12)
    three = lambda a, b: [Gf.Vec3f(*(rng.uniform(a, b) for _ in range(3))) for _ in range(count)]
    many.CreatePrototypesRel().SetTargets(prototypes)
    many.CreateProtoIndicesAttr([rng.randrange(len(prototypes)) for _ in range(count)])
    many.CreatePositionsAttr().Set(three(-9, 9), 0)
    turned = rng.random() < 0.8
    if turned:
        if rng.random() < 0.5:
            many.CreateOrientationsAttr().Set([Gf.Quath(rotation(rng)) for _ in range(count)], 0)
        else:
            many.CreateOrientationsfAttr().Set([Gf.Quatf(rotation(rng)) for _ in range(count)], 0)
    if rng.random() < 0.5:
        many.CreateScalesAttr([Gf.Vec3f(rng.uniform(0.3, 3)) for _ in range(count)])
    if rng.random() < 0.6:
        many.CreateVelocitiesAttr().Set(three(-2, 2), 0)
        # The SDK does not turn instances without orientations when extrapolating.
        if turned and rng.random() < 0.7:
            many.CreateAngularVelocitiesAttr().Set(three(-90, 90), 0)
    ids = list(range(100, 100 + count))
    if rng.random() < 0.5:
        many.CreateIdsAttr(ids)
    else:
        ids = list(range(count))
    many.CreateInvisibleIdsAttr([i for i in ids if rng.random() < 0.2])
    # The reader uses the default time, where values equal those of the sample.
    for name in ("positions", "orientations", "orientationsf", "velocities", "angularVelocities"):
        attribute = many.GetPrim().GetAttribute(name)
        if attribute.HasAuthoredValue():
            attribute.Set(attribute.Get(0))
    stage.Save()
    return stage, many, ids


def run_instancer(binary, directory, seed):
    rng = random.Random(seed)
    path = directory / f"many-{seed}.usda"
    stage, many, ids = random_instancer(rng, path)
    output = directory / f"many-{seed}.written.usda"
    result = subprocess.run(
        [str(binary), "instances", str(path), str(output)],
        capture_output=True, text=True, timeout=60,
    )
    assert result.returncode == 0, (seed, result.stderr[-600:])
    lines = result.stdout.splitlines()
    rows = [line.split()[1:] for line in lines if line.startswith("ROW ")]
    protos = many.GetPrototypesRel().GetTargets()
    indices = many.GetProtoIndicesAttr().Get()
    hidden = set(many.GetInvisibleIdsAttr().Get())

    def world(instancer, path, instance, time):
        scene = instancer.GetPrim().GetStage()
        cache = UsdGeom.XformCache(time)
        placed = instancer.ComputeInstanceTransformsAtTime(
            time, 0 if time < 1 else time, instancer.IncludeProtoXform, instancer.IgnoreMask
        )
        inside = Gf.Matrix4d(1)
        prim = scene.GetPrimAtPath(path)
        while prim.GetPath() != protos[indices[instance]]:
            inside *= UsdGeom.Xformable(prim).GetLocalTransformation(time)
            prim = prim.GetParent()
        outer = cache.GetLocalToWorldTransform(instancer.GetPrim())
        return inside * placed[instance] * outer

    expected = set()
    for i, k in enumerate(indices):
        if ids[i] in hidden:
            continue
        for prim in Usd.PrimRange(stage.GetPrimAtPath(protos[k])):
            body = prim.HasAPI(UsdPhysics.RigidBodyAPI)
            above = prim.GetParent().HasAPI(UsdPhysics.RigidBodyAPI)
            if body or (prim.HasAPI(UsdPhysics.CollisionAPI) and not above):
                expected.add((str(prim.GetPath()), i, ids[i], int(body)))
    assert {(r[0], int(r[1]), int(r[2]), int(r[3])) for r in rows} == expected, seed
    step = 1e-4
    for row in rows:
        name, instance = row[0], int(row[1])
        values = list(map(float, row[4:]))
        reference = world(many, name, instance, 0)
        assert difference(reference, Gf.Matrix4d(*values[:16])) < 1e-6, (seed, name, instance)
        p, q, s = values[16:19], values[19:23], values[23:26]
        rebuilt = matrix(Gf.Quatd(*q), p, s)
        # Half precision rotations are not exactly orthogonal.
        assert difference(reference, rebuilt) < 3e-3, (seed, name, instance, reference, rebuilt)
        if many.GetVelocitiesAttr().HasAuthoredValue():
            later = world(many, name, instance, step).ExtractTranslation()
            speed = (later - reference.ExtractTranslation()) / step
            for a, b in zip(values[26:29], speed, strict=True):
                assert abs(a - b) < 2e-2 * max(1, speed.GetLength()), (seed, name, values, speed)
        else:
            assert all(map(math.isnan, values[26:29])), seed
        spins = many.GetAngularVelocitiesAttr().Get()
        if spins:
            outer = UsdGeom.XformCache().GetLocalToWorldTransform(many.GetPrim())
            turn = Gf.Transform(outer).GetRotation()
            for a, b in zip(values[29:32], turn.TransformDir(spins[instance]), strict=True):
                assert abs(a - b) < 1e-3, (seed, name, values)
    if "WRITTEN" not in lines:
        raise AssertionError((seed, lines[-1]))
    written = Usd.Stage.Open(str(output))
    again = UsdGeom.PointInstancer(written.GetPrimAtPath("/World/Many"))
    moved = 0
    for i, row in enumerate(rows):
        name, instance = row[0], int(row[1])
        # Exporting flattens, so prototype paths are unchanged.
        now = world(again, name, instance, 3)
        if row[3] == "0":
            continue
        q = Gf.Quatd(0.6, 0, 0.8, 0) if i % 2 else Gf.Quatd(0.5, -0.5, 0.5, 0.5)
        scales = list(map(float, row[27:30]))
        wanted = matrix(q, (i * 1.5 - 2, i % 3, 4), scales)
        assert difference(wanted, now) < 2e-3, (seed, name, instance, wanted, now)
        # The default time keeps the captured pose.
        before = written.GetPrimAtPath("/World/Many").GetAttribute("positions").Get()
        assert before == many.GetPositionsAttr().Get(), seed
        moved += 1
    return len(rows), moved


def check(directory, compile_consumer, root, packages, count=60, first=0):
    work = directory / "sequences"
    work.mkdir()
    (work / "empty.layer").write_text("#usda 1.0\n")
    binary = work / "state-sequence"
    compile_consumer(root / "tests/reference/state_sequence.mojo", binary, packages)
    seeds = range(first, first + count)
    with ThreadPoolExecutor(2) as pool:
        poses = list(pool.map(lambda s: run_sequence(binary, work, s), seeds))
        rows = list(pool.map(lambda s: run_instancer(binary, work, s), seeds))
    return {
        "status": "passed",
        "sequences": count,
        "composed_poses": sum(poses),
        "instanced_rows": sum(r[0] for r in rows),
        "instanced_writes": sum(r[1] for r in rows),
    }
