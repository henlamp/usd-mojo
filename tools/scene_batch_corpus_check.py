"""Compare packed geometry and a fixed-base articulation on pinned external assets."""

import argparse
import subprocess
import tempfile
from collections import deque
from pathlib import Path

from build import BUILD, ROOT, build, require_compile
from corpus import verify
from pxr import Sdf, Usd, UsdGeom, UsdPhysics


def mesh_reference(stage, root):
    sources = {}
    instances = 0
    for prim in Usd.PrimRange(stage.GetPrimAtPath(root), Usd.TraverseInstanceProxies()):
        if not UsdGeom.Mesh(prim):
            continue
        instances += 1
        source = prim.GetPrimInPrototype() if prim.IsInstanceProxy() else prim
        if source.GetPath() in sources:
            continue
        mesh = UsdGeom.Mesh(source)
        api = UsdGeom.PrimvarsAPI(source)
        normals = api.GetPrimvar("normals")
        uv = api.GetPrimvar("st")
        n = (
            normals.ComputeFlattened()
            if normals and normals.GetAttr().HasAuthoredValueOpinion()
            else mesh.GetNormalsAttr().Get()
        )
        st = (
            uv.ComputeFlattened()
            if uv and uv.GetAttr().HasAuthoredValueOpinion()
            else None
        )
        sources[source.GetPath()] = (
            len(mesh.GetPointsAttr().Get()),
            len(mesh.GetFaceVertexCountsAttr().Get()),
            len(n or []),
            len(st or []),
        )
    return [
        instances,
        len(sources),
        *(sum(row[i] for row in sources.values()) for i in range(4)),
    ]


def articulation_reference(stage, root):
    parsed = UsdPhysics.UsdPhysicsLoadStageFromPrimRange(stage, [Sdf.Path("/")])
    desc = {
        str(path): record
        for kind, (paths, records) in parsed.items()
        if str(kind) == "Articulation"
        for path, record in zip(paths, records)
    }[root]
    assert desc.isValid and len(desc.rootPrims) == 1
    joints = {
        str(path): (str(record.body0), str(record.body1))
        for kind, (paths, records) in parsed.items()
        if str(kind).endswith("Joint")
        for path, record in zip(paths, records)
        if record.isValid and path in desc.articulatedJoints
    }
    first, second = joints[str(desc.rootPrims[0])]
    assert bool(first) != bool(second)
    base = first or second
    parents = {base: ""}
    queue = deque([base])
    while queue:
        parent = queue.popleft()
        for a, b in joints.values():
            child = b if a == parent else a if b == parent else ""
            if child and child not in parents:
                parents[child] = parent
                queue.append(child)
    assert set(parents) == {str(p) for p in desc.articulatedBodies if not p.isEmpty}
    return parents, joints


def compare_corpus(corpus, executable):
    cases = (
        (
            "robot",
            corpus / "robot/yamlab/robot/yam/arm/yam.usd",
            "/yam_new_gripper",
            "/yam_new_gripper/arm",
        ),
        (
            "sedan",
            corpus
            / "vehicles/full_assets/Vehicles/USD_Mini_Car_Kit/assets/vehicles/sedan/asset/sedanFullAsset.usda",
            "/sedanAsset",
            None,
        ),
    )
    results = {}
    for name, path, root, articulation in cases:
        stage = Usd.Stage.Open(str(path))
        assert stage and not stage.GetCompositionErrors()
        result = subprocess.check_output(
            [str(executable), str(path), root]
            + ([articulation] if articulation else []),
            text=True,
            timeout=300,
        )
        rows = [line.split("\t") for line in result.splitlines()]
        mesh = [row for row in rows if row[0] == "MESH"]
        assert len(mesh) == 1
        counts = list(map(int, mesh[0][1:]))
        assert counts == mesh_reference(stage, root)
        entry = dict(
            zip(
                ("instances", "sources", "points", "faces", "normals", "uvs"),
                counts,
                strict=True,
            )
        )
        if articulation:
            parents, joints = articulation_reference(stage, articulation)
            assert {row[1]: row[2] for row in rows if row[0] == "BODY"} == parents
            assert {
                row[1]: tuple(row[2:]) for row in rows if row[0] == "JOINT"
            } == joints
            entry.update(bodies=len(parents), joints=len(joints))
        results[name] = {"status": "passed", **entry}
        print("PASS", path.name, entry, flush=True)
    return results


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--corpus", type=Path, required=True)
    corpus = parser.parse_args().corpus.resolve()
    receipt = verify(corpus)
    build()
    with tempfile.TemporaryDirectory(
        prefix="scene-batch-corpus-", dir=BUILD
    ) as directory:
        executable = Path(directory) / "probe"
        require_compile(
            ROOT / "tests/scene_batch_corpus.mojo", executable, ROOT / "src"
        )
        compare_corpus(corpus, executable)
    assert verify(corpus) == receipt


if __name__ == "__main__":
    main()
