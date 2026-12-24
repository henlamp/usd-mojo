"""Compare packed geometry and a fixed-base articulation on pinned external assets."""

import argparse
import struct
import subprocess
import tempfile
from collections import deque
from pathlib import Path

from build import BUILD, ROOT, build, require_compile
from corpus import verify
from physics_snapshot_check import compare_issues
from pxr import Sdf, Usd, UsdGeom, UsdPhysics


def surface_reference(prim):
    api = UsdGeom.PrimvarsAPI(prim)
    mesh = UsdGeom.Mesh(prim)

    def read(name):
        var = api.FindPrimvarWithInheritance(name)
        if var and var.GetAttr().HasAuthoredValueOpinion():
            value = var.ComputeFlattened() if var.GetAttr().Get() is not None else None
            return (str(var.GetInterpolation()), value) if value is not None else ("", ())
        if name == "normals" and mesh.GetNormalsAttr().HasAuthoredValueOpinion():
            value = mesh.GetNormalsAttr().Get()
            if value is not None:
                return str(mesh.GetNormalsInterpolation()), value
        return "", ()

    def digest(values):
        result = 14695981039346656037
        for vector in values:
            for component in vector:
                word = struct.unpack("<I", struct.pack("<f", component))[0]
                result = ((result ^ word) * 1099511628211) & ((1 << 64) - 1)
        return result

    n_mode, normals = read("normals")
    u_mode, uvs = read("st")
    return (n_mode, len(normals), digest(normals), u_mode, len(uvs), digest(uvs))


def mesh_reference(stage, root):
    sources = {}
    instances = {}
    for prim in Usd.PrimRange(stage.GetPrimAtPath(root), Usd.TraverseInstanceProxies()):
        if not UsdGeom.Mesh(prim):
            continue
        instances[str(prim.GetPath())] = surface_reference(prim)
        source = prim.GetPrimInPrototype() if prim.IsInstanceProxy() else prim
        if source.GetPath() in sources:
            continue
        mesh = UsdGeom.Mesh(source)
        sources[source.GetPath()] = (
            len(mesh.GetPointsAttr().Get()),
            len(mesh.GetFaceVertexCountsAttr().Get()),
        )
    return [
        len(instances),
        len(sources),
        *(sum(row[i] for row in sources.values()) for i in range(2)),
    ], instances


def compare_mesh_rows(stage, root, rows):
    mesh = [row for row in rows if row[0] == "MESH"]
    assert len(mesh) == 1
    counts = list(map(int, mesh[0][1:]))
    geometry, expected = mesh_reference(stage, root)
    assert counts[:4] == geometry
    observed, surfaces = {}, {}
    for row in rows:
        if row[0] != "SURFACE":
            continue
        _, path, index, nm, nn, nh, um, un, uh = row
        value = (nm, int(nn), int(nh), um, int(un), int(uh))
        assert path not in observed
        observed[path] = value
        assert surfaces.setdefault(int(index), value) == value
    assert observed == expected, (observed.keys() ^ expected.keys(),
                                  [p for p in observed.keys() & expected.keys() if observed[p] != expected[p]])
    assert set(surfaces) == set(range(len(surfaces)))
    assert counts[4:] == [sum(row[i] for row in surfaces.values()) for i in (1, 4)]
    return counts


def compare_mesh(executable, path, root):
    stage = Usd.Stage.Open(str(path))
    assert stage and not stage.GetCompositionErrors()
    output = subprocess.check_output([str(executable), str(path), root], text=True, timeout=300)
    return compare_mesh_rows(stage, root, [line.split("\t") for line in output.splitlines()])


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
        counts = compare_mesh_rows(stage, root, rows)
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
            entry.update(
                bodies=len(parents), joints=len(joints), issues=compare_issues(stage, rows)
            )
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
            ROOT / "tests/reference/scene_batch_corpus.mojo", executable, ROOT / "src"
        )
        compare_corpus(corpus, executable)
    assert verify(corpus) == receipt


if __name__ == "__main__":
    main()
