"""Compare native parsed physics descriptor identities and connectivity with USD."""

import math
import subprocess
from pathlib import Path

from pxr import Sdf, Usd, UsdGeom, UsdPhysics, UsdShade
from robot_check import check as check_robot


FIXTURES = (
    "physics_box.usda",
    "physics_chain.usda",
    "physics_inventory_instances.usda",
    "physics_issues.usda",
    "physics_frames.usda",
    "physics_units.usda",
    "batched_scene.usda",
    "articulations.usda",
    "instanced_colliders.usda",
    "simulation.usda",
)
DOFS = {"distance", "transX", "transY", "transZ", "rotX", "rotY", "rotZ"}
DRIVES = {"D6Joint": DOFS, "RevoluteJoint": {"angular"}, "PrismaticJoint": {"linear"}}
AXES = {"CapsuleShape", "Capsule1Shape", "CylinderShape", "Cylinder1Shape", "ConeShape", "PlaneShape"}


def issue_reference(stage):
    """Derive the expected issues from authored values and parsed identities."""
    issues = set()
    parsed = UsdPhysics.UsdPhysicsLoadStageFromPrimRange(stage, [Sdf.Path("/")])

    def is_zero(q):
        return max(abs(q.GetReal()), *map(abs, q.GetImaginary())) < 1e-11

    def physics_material(prim):
        bound, _ = UsdShade.MaterialBindingAPI(prim).ComputeBoundMaterial("physics")
        if bound and bound.GetPrim().HasAPI(UsdPhysics.MaterialAPI):
            return bound.GetPath()

    def orientation(prim):
        while prim and not prim.IsPseudoRoot():
            xform = UsdGeom.Xformable(prim)
            if xform:
                for op in xform.GetOrderedXformOps():
                    if op.GetOpType() == UsdGeom.XformOp.TypeOrient:
                        value = op.GetAttr().Get()
                        if value is not None and is_zero(value):
                            issues.add((str(prim.GetPath()), op.GetName(), "warning", "zero_quaternion"))
                if xform.GetResetXformStack():
                    return
            prim = prim.GetParent()

    for kind, (paths, records) in parsed.items():
        kind = str(kind)
        for path, record in zip(paths, records, strict=True):
            prim = stage.GetPrimAtPath(path)

            def add(name, code, severity="error"):
                issues.add((str(path), name, severity, code))

            if kind == "RigidBody" or kind.endswith("Shape"):
                orientation(prim)
            if kind.endswith("Shape") and record.isValid:
                bound = physics_material(prim)
                if bound and bound not in record.materials:
                    add("apiSchemas", "ignored_material")
                if kind == "MeshShape":
                    for child in prim.GetChildren():
                        subset = UsdGeom.Subset(child)
                        if not subset or subset.GetElementTypeAttr().Get() != "face":
                            continue
                        part = physics_material(child)
                        applied = "MaterialBindingAPI" in child.GetAppliedSchemas()
                        if part and part != bound and not applied:
                            issues.add((str(child.GetPath()), "apiSchemas", "error", "ignored_material"))
            if kind == "Scene":
                if -0.5e38 <= prim.GetAttribute("physics:gravityMagnitude").Get() < 0:
                    add("physics:gravityMagnitude", "negative_gravity")
            axis = "axis" if kind in AXES else "physics:axis"
            if kind in AXES | {"RevoluteJoint", "PrismaticJoint", "SphericalJoint"}:
                if prim.GetAttribute(axis).Get() not in {"X", "Y", "Z"}:
                    add(axis, "unknown_axis")
            if not kind.endswith("Joint"):
                continue
            for side in "01":
                if is_zero(prim.GetAttribute("physics:localRot" + side).Get()):
                    add("physics:localRot" + side, "zero_quaternion", "warning")
                rel = prim.GetRelationship("physics:body" + side)
                targets = rel.GetTargets()
                if len(targets) > 1:
                    add(rel.GetName(), "multiple_joint_targets")
                specs = rel.GetPropertyStack()
                authored = specs[0].targetPathList.GetAppliedItems() if specs else []
                if targets and len(authored) > len(targets):
                    add(rel.GetName(), "missing_joint_target")
                target = stage.GetPrimAtPath(targets[0]) if targets else None
                if target:
                    orientation(target)
                elif targets or any(
                    spec.targetPathList.GetAppliedItems() for spec in rel.GetPropertyStack()
                ):
                    add(rel.GetName(), "missing_joint_target")
            if kind in {"RevoluteJoint", "SphericalJoint"}:
                names = (
                    ("physics:lowerLimit", "physics:upperLimit")
                    if kind == "RevoluteJoint"
                    else ("physics:coneAngle0Limit", "physics:coneAngle1Limit")
                )
                values = [prim.GetAttribute(name).Get() for name in names]
                bound = [
                    abs(v) < 0.5e38 and (kind == "RevoluteJoint" or v >= 0) for v in values
                ]
                if bound[0] != bound[1]:
                    add(names[bound.index(True)], "one_sided_limit")
            for schema in prim.GetAppliedSchemas():
                family, _, instance = schema.partition(":")
                if family == "PhysicsLimitAPI" and not (kind == "D6Joint" and instance in DOFS):
                    add("apiSchemas", "ignored_joint_api", "warning")
                if family == "PhysicsDriveAPI":
                    name = f"drive:{instance}:physics:type"
                    if instance not in DRIVES.get(kind, ()):
                        add("apiSchemas", "ignored_joint_api", "warning")
                    elif prim.GetAttribute(name).Get() not in {"force", "acceleration"}:
                        add(name, "unknown_drive_type")
    for instancer in stage.Traverse(Usd.TraverseInstanceProxies()):
        path = instancer.GetPath()
        above = [stage.GetPrimAtPath(p) for p in path.GetPrefixes()[:-1]]
        # An instancer inside another one is skipped together with it.
        if not instancer.IsA(UsdGeom.PointInstancer) or any(
            p.IsA(UsdGeom.PointInstancer) for p in above
        ):
            continue
        for target in UsdGeom.PointInstancer(instancer).GetPrototypesRel().GetForwardedTargets():
            inside = Usd.PrimRange(
                stage.GetPrimAtPath(target), Usd.TraverseInstanceProxies(Usd.PrimAllPrimsPredicate)
            )
            schemas = {"PhysicsRigidBodyAPI", "PhysicsCollisionAPI"}
            if any(
                schemas & set(p.GetAppliedSchemas()) or p.IsA(UsdPhysics.Joint) for p in inside
            ):
                above = [stage.GetPrimAtPath(p) for p in target.GetPrefixes()]
                skipped = any(
                    p.IsA(UsdGeom.PointInstancer) or not Usd.PrimDefaultPredicate(p) for p in above
                )
                code = "skipped_instancer" if skipped else "parsed_prototype"
                issues.add((str(path), "prototypes", "error", code))
    return issues


def compare_issues(stage, rows):
    observed = {tuple(row[1:]) for row in rows if row[0] == "ISSUE"}
    expected = issue_reference(stage)
    assert observed == expected, (observed - expected, expected - observed)
    return len(expected)


def check(root: Path, directory: Path, compile_consumer, imports: Path):
    executable = directory / "physics-snapshot"
    compile_consumer(root / "tests/reference/physics_snapshot.mojo", executable, imports)
    agreement = directory / "physics-agreement"
    compile_consumer(root / "tests/integration/physics_agreement.mojo", agreement, imports)
    fixtures = [str(root / "tests/fixtures" / name) for name in FIXTURES]
    # The robot authored through this library must parse like any other scene.
    robot = check_robot(directory, compile_consumer, root, imports)
    fixtures.append(str(directory / "robot.usda"))
    subprocess.run([str(agreement), *fixtures], check=True)
    compared = 0
    numeric = 0
    issues = 0

    def components(value):
        if hasattr(value, "GetReal"):
            return [float(value.GetReal()), *map(float, value.GetImaginary())]
        try:
            return [float(x) for x in value]
        except TypeError:
            return [float(value)]

    link_attributes = {
        "collisions": "collisions",
        "filteredCollisions": "filteredCollisions",
        "owners": "simulationOwners",
        "materials": "materials",
        "collisionGroups": "collisionGroups",
        "roots": "rootPrims",
        "bodies": "articulatedBodies",
        "joints": "articulatedJoints",
        "filteredGroups": "filteredGroups",
        "mergedGroups": "mergedGroups",
        "body0": "body0",
        "body1": "body1",
        "rel0": "rel0",
        "rel1": "rel1",
        "rigidBody": "rigidBody",
    }
    for filename in fixtures:
        stage = Usd.Stage.Open(filename)
        wanted = UsdPhysics.UsdPhysicsLoadStageFromPrimRange(stage, [Sdf.Path("/")])
        records = {}
        links = {}
        numbers = {}
        rows = [
            line.split("\t")
            for line in subprocess.check_output(
                [str(executable), filename], text=True
            ).splitlines()
        ]
        issues += compare_issues(stage, rows)
        for row in rows:
            if row[0] == "RECORD":
                records[(row[1], row[2])] = row[3] == "1"
            if row[0] == "LINK":
                links.setdefault((row[1], row[2], row[3]), []).append(row[4])
            if row[0] == "NUM":
                numbers.setdefault((row[1], row[2], row[3]), []).append(float(row[4]))
        expected = {}
        for kind, (paths, descriptors) in wanted.items():
            for path, desc in zip(paths, descriptors, strict=True):
                key = (str(path), str(kind))
                expected[key] = desc.isValid
                if desc.isValid:
                    for field, attribute in link_attributes.items():
                        if not hasattr(desc, attribute):
                            continue
                        value = getattr(desc, attribute)
                        target = (
                            ([str(value)] if str(value) else [])
                            if isinstance(value, Sdf.Path)
                            else [str(p) for p in value]
                        )
                        assert links.get((*key, field), []) == target, (
                            key,
                            field,
                            target,
                            links.get((*key, field), []),
                        )
                        compared += 1
                    fields = {
                        "gravityDirection": "gravityDirection",
                        "gravityMagnitude": "gravityMagnitude",
                        "staticFriction": "staticFriction",
                        "dynamicFriction": "dynamicFriction",
                        "restitution": "restitution",
                        "density": "density",
                        "radius": "radius",
                        "halfExtents": "halfExtents",
                        "halfHeight": "halfHeight",
                        "topRadius": "topRadius",
                        "bottomRadius": "bottomRadius",
                        "breakForce": "breakForce",
                        "breakTorque": "breakTorque",
                        "excludeFromArticulation": "excludeFromArticulation",
                        "collisionEnabled": "collisionEnabled",
                        "linearVelocity": "linearVelocity",
                        "angularVelocity": "angularVelocity",
                        "startsAsleep": "startsAsleep",
                        "kinematic": "kinematicBody",
                        "position0": "localPose0Position",
                        "orientation0": "localPose0Orientation",
                        "position1": "localPose1Position",
                        "orientation1": "localPose1Orientation",
                    }
                    if str(kind) == "RigidBody":
                        fields.update(
                            position="position",
                            orientation="rotation",
                            scale="scale",
                            enabled="rigidBodyEnabled",
                        )
                    elif str(kind).endswith("Shape"):
                        fields.update(
                            position="localPos",
                            orientation="localRot",
                            scale="localScale",
                            enabled="collisionEnabled",
                        )
                    elif str(kind).endswith("Joint"):
                        fields.update(enabled="jointEnabled")
                    for field, attribute in fields.items():
                        if not hasattr(desc, attribute) or (*key, field) not in numbers:
                            continue
                        actual = numbers[(*key, field)]
                        reference = components(getattr(desc, attribute))
                        assert len(actual) == len(reference) and all(
                            math.isclose(a, b, rel_tol=1e-6, abs_tol=1e-7)
                            or (math.isnan(a) and math.isnan(b))
                            for a, b in zip(actual, reference, strict=True)
                        ), (key, field, actual, reference)
                        numeric += len(actual)
        assert records == expected, (filename, records, expected)
    return {
        "status": "passed",
        "sdk_link_groups": compared,
        "sdk_numeric_components": numeric,
        "sdk_issues": issues,
        "fixtures": len(fixtures),
        "authored_robot": robot,
    }
