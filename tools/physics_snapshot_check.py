"""Compare native parsed physics descriptor identities and connectivity with USD."""

import math
import subprocess
from pathlib import Path

from pxr import Sdf, Usd, UsdPhysics


def check(root: Path, directory: Path, compile_consumer, imports: Path):
    executable = directory / "physics-snapshot"
    compile_consumer(root / "tests/reference/physics_snapshot.mojo", executable, imports)
    compared = 0
    numeric = 0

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
    for name in (
        "physics_box.usda",
        "physics_chain.usda",
        "physics_inventory_instances.usda",
    ):
        filename = root / "tests/fixtures" / name
        stage = Usd.Stage.Open(str(filename))
        wanted = UsdPhysics.UsdPhysicsLoadStageFromPrimRange(stage, [Sdf.Path("/")])
        records = {}
        links = {}
        numbers = {}
        for line in subprocess.check_output(
            [str(executable), str(filename)], text=True
        ).splitlines():
            row = line.split("\t")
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
        assert records == expected, (name, records, expected)
    return {
        "status": "passed",
        "sdk_link_groups": compared,
        "sdk_numeric_components": numeric,
        "fixtures": 3,
    }
