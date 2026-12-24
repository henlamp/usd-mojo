"""Independent SDK fixtures/oracles for the development scene APIs."""
import json
import math
import shutil
import subprocess
from pathlib import Path

from pxr import Gf, Sdf, Usd, UsdShade
from pipeline_check import check as check_pipeline
from skinning_check import check as check_skinning


def flatten(item):
    """Flatten SDK numeric/compound values without depending on bridge code."""
    if isinstance(item, Gf.Quatf | Gf.Quatd | Gf.Quath):
        return [item.GetReal(), *item.GetImaginary()]
    if isinstance(item, Sdf.AssetPath):
        return [item.path]
    if isinstance(item, Sdf.TimeCode):
        return [float(item)]
    if isinstance(item, str | int | float | bool):
        return [item]
    return [part for child in item for part in flatten(child)]


def fixture(directory: Path) -> Path:
    source = Path(__file__).resolve().parents[1] / "tests/fixtures/expansion"
    shutil.copytree(source, directory, dirs_exist_ok=True)
    return directory / "domains.usda"


def check(directory: Path, compile_consumer, root: Path, imports: Path) -> dict:
    work = directory / "expansion"
    work.mkdir()
    (work / "assets").mkdir()
    (work / "assets/resolver-target.usda").write_text('#usda 1.0\ndef Xform "Model" {\n double gain = 42\n}\n')
    (work / "resolver-root.usda").write_text('#usda 1.0\ndef Xform "Model" (prepend references = @resolver-target.usda@</Model>) {}\n')
    # The editing test writes independent files. SDK verifies the persisted result,
    # which excludes the stronger anonymous session value 9.
    for name in ("editing", "composition"):
        binary = work / name
        compile_consumer(root / f"tests/integration/{name}.mojo", binary, imports)
        subprocess.run([str(binary), str(work)], check=True)
    persisted = Usd.Stage.Open(str(work / "root.usda"))
    assert persisted.GetPrimAtPath("/World/Robot").GetAttribute("tuning").Get() == 3
    assert persisted.GetPrimAtPath("/World/RefCopy").GetAttribute("tuning").Get() == 3
    assert persisted.GetPrimAtPath("/World/Watcher").GetRelationship("watch").GetTargets() == []
    assert not persisted.GetPrimAtPath("/World/Moved")
    nested = persisted.GetPrimAtPath("/World").GetCustomDataByKey("nested")
    assert nested == {"unsigned": 2**64 - 1, "signed": -(2**63)}
    reference = persisted.GetRootLayer().GetPrimAtPath("/World/Timed").referenceList.prependedItems[0]
    assert reference.layerOffset == Sdf.LayerOffset(5, 2)
    arcs = Usd.Stage.Open(str(work / "arc-root.usda"))
    spec = arcs.GetRootLayer().GetPrimAtPath("/Ref")
    assert spec.referenceList.explicitItems[0].layerOffset == Sdf.LayerOffset(7, 2)
    assert not list(spec.variantSets.keys())
    assert arcs.GetPrimAtPath("/Payload").GetAttribute("tuning").Get() == 3
    assert arcs.GetPrimAtPath("/Derived").GetAttribute("gain").Get() == 8
    path = fixture(work)
    (work / "unresolved.usda").write_text('#usda 1.0\ndef Xform "Missing" (prepend references = @missing.usda@) {}\n')
    (work / "broken-instancer.usda").write_text("""#usda 1.0
def PointInstancer "Trees" {
    rel prototypes = [</Trees/Oak>, </Trees/Pine>]
    int[] protoIndices = [0, 1]
    point3f[] positions = [(0, 0, 0), (5, 0, 0)]
    def Cube "Oak" {}
}
""")
    binary = work / "domains"
    compile_consumer(root / "tests/integration/domains.mojo", binary, imports)
    result = subprocess.check_output([str(binary), str(path), str(work)], text=True)
    stage = Usd.Stage.Open(str(path))
    fallback = UsdShade.Material(stage.GetPrimAtPath("/World/Fallback"))
    for context in ("unknown", "empty", "broken", "cycle", "ri", "graph"):
        nodes = {line.split()[2] for line in result.splitlines() if line.startswith("GRAPH " + context + " ")}
        for terminal in ("surface", "displacement", "volume"):
            source = getattr(fallback, "Compute" + terminal.capitalize() + "Source")(context)[0]
            assert source and str(source.GetPath()) in nodes, (context, terminal, nodes)
        if context in {"ri", "graph"}:
            assert "/World/Fallback/surface" not in nodes, (context, nodes)
    checked = 0
    seen = set()
    for line in result.splitlines():
        if not line.startswith("VALUE "):
            continue
        _, prim, attribute, type_name, channel, index, observed = line.split()
        value = stage.GetPrimAtPath(prim).GetAttribute(attribute).Get()
        identity = (prim, attribute, int(index))
        assert identity not in seen, line
        seen.add(identity)
        expected = flatten(value)[int(index)]
        if channel == "T":
            assert observed == str(expected), line
        elif channel in {"I", "U"}:
            assert int(observed) == int(expected), line
        else:
            actual, reference = float(observed), float(expected)
            if math.isfinite(reference):
                assert abs(actual - reference) <= 1e-5 * max(1, abs(reference)), line
            else:
                assert actual == reference or math.isnan(actual) and math.isnan(reference), line
        assert type_name == str(stage.GetPrimAtPath(prim).GetAttribute(attribute).GetTypeName()), line
        checked += 1
    assert checked > 100, checked
    expected_keys = set()
    for prim in stage.Traverse():
        for attr in prim.GetAttributes():
            value = attr.Get()
            if value is not None:
                for index, component in enumerate(flatten(value)):
                    if component != "":
                        expected_keys.add((str(prim.GetPath()), str(attr.GetName()), index))
    assert seen == expected_keys, (expected_keys - seen, seen - expected_keys)
    package = Usd.Stage.Open(str(work / "scene.usdz"))
    assert package.GetPrimAtPath("/Rig/Skeleton")
    assert package.GetPrimAtPath("/Animated").GetAttribute("gain").Get(5) == 6
    frozen = Usd.Stage.Open(str(work / "frozen.usda"))
    assert frozen.GetPrimAtPath("/World/Cube").GetAttribute("size").Get() == 2
    assert stage.GetPrimAtPath("/World/Cube").GetAttribute("size").Get() == 2
    for folder, name in (("integration", "changes"), ("unit", "expansion_errors")):
        binary = work / name
        compile_consumer(root / f"tests/{folder}/{name}.mojo", binary, imports)
        subprocess.run([str(binary), str(work)], check=True)
    assert not (work / "unsaved.usdz").exists()
    assert not (work / "unresolved.usdz").exists()
    binary = work / "scene_handoff"
    compile_consumer(root / "examples/scene_handoff.mojo", binary, imports)
    output = subprocess.check_output([str(binary), str(path)], text=True)
    assert "JOINT /World/Joint /World/Cube 25.0" in output, output
    assert output.splitlines()[-1].split()[-3:] == ["1", "1", "3.0"], output
    return {"status": "passed", "sdk_value_components": checked, "editing_roundtrip": True, "usdz_roundtrip": True,
            "skinning": check_skinning(directory, compile_consumer, root, imports),
            "compound_pipeline": check_pipeline(directory, compile_consumer, root, imports)}


if __name__ == "__main__":
    from build import BUILD, ROOT, require_compile
    import tempfile
    directory = Path(tempfile.mkdtemp(prefix="expansion-", dir=BUILD))
    print("Evidence directory:", directory, flush=True)
    report = check(directory, require_compile, ROOT, ROOT / "src")
    (BUILD / "expansion-verification.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))
