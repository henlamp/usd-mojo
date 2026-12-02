"""Compare general information to independently authored official SDK scenes."""

import shutil
import subprocess
from pathlib import Path

from pxr import Sdf, Usd, UsdGeom


def fixtures(directory: Path):
    source = Path(__file__).resolve().parents[1] / "tests/fixtures/information"
    shutil.copytree(source, directory, dirs_exist_ok=True)
    asset = directory / "assets/model.usda"
    (asset.parent / "texture.bin").write_bytes(b"asset-resolution-probe")
    root = directory / "information.usda"
    # Preserve the absolute authored reference/payload used by the SDK oracle.
    layer = Sdf.Layer.FindOrOpen(str(root))
    assert layer.UpdateCompositionAssetDependency("assets/model.usda", str(asset.resolve()))
    layer.Save()
    return root, asset, directory / "broken-reference.usda"


def check_information(directory, compile_consumer, root, imports):
    fixture, asset, broken = fixtures(directory)
    binary = directory / "information"
    compile_consumer(root / "tests/reference/information.mojo", binary, imports)
    output = subprocess.check_output(
        [
            str(binary),
            str(fixture),
            str(directory / "payload-authored.usda"),
            str(asset),
            str(broken),
        ],
        text=True,
    )
    s = Usd.Stage.Open(str(fixture), load=Usd.Stage.LoadNone)
    p = s.GetPrimAtPath("/World/Instance/Mesh")
    w = s.GetPrimAtPath("/World")
    expected = []

    def row(tag, *v):
        expected.append((tag, *v))

    def rows(tag, values):
        for value in values:
            row(tag, str(value))

    row(
        "TIME",
        s.GetStartTimeCode(),
        s.GetEndTimeCode(),
        s.GetTimeCodesPerSecond(),
        s.GetFramesPerSecond(),
        int(s.HasAuthoredTimeCodeRange()),
    )
    rows("PATH", [p.GetPath() for p in s.Traverse()])
    rows(
        "EXPANDED",
        [p.GetPath() for p in Usd.PrimRange.Stage(s, Usd.TraverseInstanceProxies())],
    )
    rows("ALL", [p.GetPath() for p in s.TraverseAll()])
    rows("LOADABLE", sorted(s.FindLoadable()))
    rows("LOADED", sorted(s.GetLoadSet()))
    row("LAYERS", len(s.GetLayerStack()))
    row("PROTOTYPES", len(s.GetPrototypes()))
    i = s.GetPrimAtPath("/World/Instance")
    row(
        "INSTANCE",
        i.GetTypeName(),
        int(i.IsInstance()),
        int(i.IsLoaded()),
        int(i.HasPayload()),
        int(bool(i.GetPrototype())),
    )
    row("PROXY", int(p.IsInstanceProxy()), int(bool(p.GetPrimInPrototype())))
    rows("VSETS", w.GetVariantSets().GetNames())
    rows("VARIANTS", w.GetVariantSet("mode").GetVariantNames())
    row("CHOICE", w.GetVariantSet("mode").GetVariantSelection())
    row("TYPE", str(p.GetAttribute("points").GetTypeName()))
    rows("SAMPLE", p.GetAttribute("gain").GetTimeSamples())
    for j, v in enumerate(p.GetAttribute("textures").Get()):
        row(
            "ASSET",
            j,
            v.authoredPath,
            v.evaluatedPath or "EMPTY",
            v.resolvedPath or "EMPTY",
        )
    row("ANIMATED_ASSET", p.GetAttribute("texture").Get(5).authoredPath)
    rows("CONNECTION", w.GetAttribute("input").GetConnections())
    rows("NO_CONNECTION", w.GetAttribute("gain").GetConnections())
    rows("META_STAGE", sorted(s.GetPseudoRoot().GetAllMetadata()))
    rows("META_PRIM", sorted(w.GetAllMetadata()))
    rows("META_ATTR", sorted(w.GetAttribute("input").GetAllMetadata()))
    rows("KEY", sorted(w.GetMetadata("customData")))
    rows("NESTED_KEY", sorted(w.GetMetadataByDictKey("customData", "nested")))
    row("LEAF", "string", w.GetMetadataByDictKey("customData", "nested:label"))
    row("LAYER_LEAF", s.GetMetadataByDictKey("customLayerData", "revision"))
    row("DOC", w.GetAttribute("input").GetMetadata("documentation"))
    pv = UsdGeom.PrimvarsAPI(p).GetPrimvar("st")
    row(
        "PRIMVAR",
        pv.GetInterpolation(),
        pv.GetElementSize(),
        pv.GetUnauthoredValuesIndex(),
        len(pv.GetIndices()),
    )
    pv = UsdGeom.PrimvarsAPI(p).GetPrimvar("fallback")
    row(
        "FALLBACK",
        pv.GetInterpolation(),
        pv.GetElementSize(),
        pv.GetUnauthoredValuesIndex(),
    )
    row("NORMALS", UsdGeom.Mesh(p).GetNormalsInterpolation())
    s.Load("/World/Payload")
    rows("LOADED_AFTER", sorted(s.GetLoadSet()))
    row("PASS_INFO")
    actual = [tuple(line.split()) for line in output.splitlines()]
    assert len(actual) == len(expected), (actual, expected)
    for observed, wanted in zip(actual, expected, strict=True):
        assert len(observed) == len(wanted), (observed, wanted)
        for value, reference in zip(observed, wanted, strict=True):
            if isinstance(reference, (int, float)):
                assert abs(float(value) - reference) < 1e-8, (observed, wanted)
            else:
                assert value == reference, (observed, wanted)
    authored = Usd.Stage.Open(str(directory / "payload-authored.usda"))
    assert authored.GetRootLayer().GetPrimAtPath(
        "/Imported"
    ).payloadList.prependedItems[0].assetPath == str(asset)
    return {
        "sdk_comparison_rows": len(expected),
        "groups": [
            "resolved-assets-in-referenced-layer",
            "asset-arrays-and-time",
            "instances-prototypes-proxies",
            "payload-load-none-and-control",
            "variant-discovery",
            "stage-prim-attribute-metadata-and-dictionary-leaves",
            "connections",
            "time-range-and-samples",
            "primvar-element-size-unauthored-index-fallbacks",
            "composition-diagnostics",
            "payload-authoring",
        ],
    }
