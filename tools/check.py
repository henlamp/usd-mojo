"""Verify real USD semantics, C ABI boundaries and a precompiled consumer."""

import ctypes
import hashlib
import json
import platform
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from api_coverage import check as check_coverage
from api_reference import check as check_reference
from build import BUILD, ROOT, build, require_compile, require_rejection
from catalog_check import check as check_catalog
from check_api import check as check_api
from config import pins
from evidence import SCOPE, source_hash
from expansion_checks import check as check_expansion
from information_checks import check_information
from maturity_checks import check as check_maturity
from physics_snapshot_check import check as check_physics_snapshot
from scene_batch_corpus_check import compare_mesh
from pxr import Usd, UsdGeom
from simulation_check import check as check_simulation
from spline_check import check as check_splines
from value_checks import check_graphics, check_values


def sdk_comparison(binary: Path, fixture: Path) -> int:
    stage = Usd.Stage.Open(str(fixture))
    prim = stage.GetPrimAtPath("/World/Robot/Triangle")
    geom = UsdGeom.Mesh(prim)
    expected = []
    for item in stage.Traverse():
        expected.append(("PATH", str(item.GetPath()), str(item.GetTypeName())))
    for frame in range(3):
        expected.append(("GAIN", frame, prim.GetAttribute("gain").Get(frame)))
        points = [float(v) for p in geom.GetPointsAttr().Get(frame) for v in p]
        counts = geom.GetFaceVertexCountsAttr().Get(frame)
        indices = geom.GetFaceVertexIndicesAttr().Get(frame)
        for name, values in (("POINT", points), ("COUNT", counts), ("INDEX", indices)):
            expected.extend((name, frame, i, v) for i, v in enumerate(values))
        matrix = UsdGeom.XformCache(frame).GetLocalToWorldTransform(prim)
        expected.extend(
            ("MATRIX", frame, r * 4 + c, matrix[r][c])
            for r in range(4)
            for c in range(4)
        )
    output = subprocess.check_output([str(binary), str(fixture)], text=True)
    actual = [tuple(line.split()) for line in output.splitlines()]
    assert len(actual) == len(expected), (len(actual), len(expected))
    for observed, wanted in zip(actual, expected, strict=True):
        assert len(observed) == len(wanted)
        for value, reference in zip(observed, wanted, strict=True):
            if isinstance(reference, (int, float)):
                assert abs(float(value) - reference) <= 1e-6, (observed, wanted)
            else:
                assert value == reference, (observed, wanted)
    return len(expected)


def abi_boundaries(library: Path, fixture: Path, directory: Path) -> None:
    lib = ctypes.CDLL(str(library))
    handle = ctypes.c_uint64
    i32, i64, text = ctypes.c_int32, ctypes.c_int64, ctypes.c_char_p
    lib.usdm_stage_open.argtypes = [text, i32]
    lib.usdm_stage_open.restype = handle
    lib.usdm_stage_close.argtypes = [handle]
    lib.usdm_stage_close.restype = None
    lib.usdm_text_snapshot.argtypes = [
        handle,
        text,
        i32,
        text,
        ctypes.c_double,
        i32,
    ]
    lib.usdm_text_snapshot.restype = handle
    lib.usdm_snapshot_text.argtypes = [handle, ctypes.c_void_p, i64]
    lib.usdm_snapshot_text.restype = i64
    lib.usdm_text_close.argtypes = [handle]
    lib.usdm_text_close.restype = None
    lib.usdm_mesh_snapshot.argtypes = [handle, text, ctypes.c_double, i32]
    lib.usdm_mesh_snapshot.restype = handle
    lib.usdm_mesh_metadata.argtypes = [handle, ctypes.POINTER(handle), i64]
    lib.usdm_mesh_metadata.restype = i32
    lib.usdm_mesh_copy.argtypes = [
        handle,
        ctypes.c_void_p,
        i64,
        ctypes.c_void_p,
        i64,
        ctypes.c_void_p,
        i64,
    ]
    lib.usdm_mesh_copy.restype = i32
    lib.usdm_mesh_close.argtypes = [handle]
    lib.usdm_mesh_close.restype = None
    lib.usdm_mesh_batch_open.argtypes = [
        handle,
        text,
        ctypes.c_double,
        i32,
        i32,
        i32,
        i32,
        i32,
        text,
    ]
    lib.usdm_mesh_batch_open.restype = handle
    lib.usdm_mesh_batch_info.argtypes = [handle, ctypes.POINTER(handle), i64]
    lib.usdm_mesh_batch_info.restype = i32
    lib.usdm_mesh_batch_close.argtypes = [handle]
    lib.usdm_mesh_batch_close.restype = None
    lib.usdm_error_kind.restype = i32
    data, number = ctypes.c_void_p, ctypes.c_double
    lib.usdm_strings_new.argtypes = []
    lib.usdm_strings_new.restype = handle
    lib.usdm_strings_append.argtypes = [handle, text]
    lib.usdm_strings_close.argtypes = [handle]
    lib.usdm_strings_close.restype = None
    lib.usdm_pose_writer_open.argtypes = [handle, handle, number, i32]
    lib.usdm_pose_writer_open.restype = handle
    lib.usdm_pose_writer_close.argtypes = [handle]
    lib.usdm_pose_writer_close.restype = None
    lib.usdm_pose_writer_write.argtypes = [
        handle, handle, data, i64, data, i64, i32, number, i32
    ]
    lib.usdm_column_writer_open.argtypes = [handle, handle, text, text]
    lib.usdm_column_writer_open.restype = handle
    lib.usdm_column_writer_close.argtypes = [handle]
    lib.usdm_column_writer_close.restype = None
    lib.usdm_column_writer_write.argtypes = [
        handle, handle, data, i64, handle, number, i32
    ]
    stage = lib.usdm_stage_open(str(fixture).encode(), 0)
    assert stage
    try:
        # Too-small buffers must fail before touching caller storage.
        guard = ctypes.create_string_buffer(b"sentinel")
        text_handle = lib.usdm_text_snapshot(stage, b"", 0, b"", 0, 1)
        assert text_handle
        try:
            assert lib.usdm_snapshot_text(text_handle, guard, 1) == -1
            assert guard.value == b"sentinel"
            assert lib.usdm_snapshot_text(text_handle, None, -1) == -1
        finally:
            lib.usdm_text_close(text_handle)
        snapshot = lib.usdm_mesh_snapshot(stage, b"/World/Robot/Triangle", 0, 1)
        assert snapshot
        try:
            mesh_fields = (handle * 6)(*([123] * 6))
            assert lib.usdm_mesh_metadata(snapshot, mesh_fields, 5) == -1
            assert list(mesh_fields) == [123] * 6
            assert lib.usdm_mesh_metadata(snapshot, None, 6) == -1
            assert lib.usdm_mesh_metadata(snapshot, mesh_fields, 6) == 0
            assert lib.usdm_mesh_copy(snapshot, guard, 1, None, 0, None, 0) == -1
            assert guard.value == b"sentinel"
            # Foreign spans can bypass compiler alias tracking; reject all writes.
            cells = (ctypes.c_int32 * 12)(*([123] * 12))
            indices = (ctypes.c_int32 * 3)(123, 123, 123)
            assert lib.usdm_mesh_copy(snapshot, cells, 9, cells, 1, indices, 3) == -1
            assert list(cells) == [123] * 12 and list(indices) == [123] * 3
            counts = (ctypes.c_int32 * 1)(123)
            address = mesh_fields[3]
            assert address
            assert lib.usdm_mesh_copy(snapshot, address, 9, counts, 1, indices, 3) == -1
            assert lib.usdm_error_kind() == 1
            assert list(counts) == [123] and list(indices) == [123] * 3
            assert ctypes.c_float.from_address(address).value == 0
        finally:
            lib.usdm_mesh_close(snapshot)
        batch = lib.usdm_mesh_batch_open(stage, b"/", 0, 1, 1, 1, 0, 1, b"")
        assert batch
        try:
            metadata = (handle * 34)(*([123] * 34))
            assert lib.usdm_mesh_batch_info(batch, metadata, 33) == -1
            assert list(metadata) == [123] * 34
            assert lib.usdm_mesh_batch_info(batch, None, 34) == -1
            assert lib.usdm_mesh_batch_info(batch, metadata, 34) == 0
            assert metadata[1] == 9 and metadata[3] == 1 and metadata[5] == 3
        finally:
            lib.usdm_mesh_batch_close(batch)
        paths = lib.usdm_strings_new()
        assert lib.usdm_strings_append(paths, b"/World/Robot") == 0
        poses = lib.usdm_pose_writer_open(stage, paths, 0, 1)
        column = lib.usdm_column_writer_open(stage, paths, b"speed", b"float3")
        lib.usdm_strings_close(paths)
        assert poses and column
        try:
            numbers = (ctypes.c_float * 4)(1, 0, 0, 0)
            write_poses, write_column = lib.usdm_pose_writer_write, lib.usdm_column_writer_write
            for position, count in ((numbers, 2), (numbers, -1), (None, 3)):
                assert write_poses(poses, stage, position, count, numbers, 4, 0, 0, 1) == -1
                assert write_column(column, stage, position, count, 7, 0, 1) == -1
                assert lib.usdm_error_kind() == 1
            assert write_poses(poses, 0, numbers, 3, numbers, 4, 0, 0, 1) == -1
            # Kind 7 is Float32; another one must not be reinterpreted.
            assert write_column(column, stage, numbers, 3, 8, 0, 1) == -1
            assert lib.usdm_error_kind() == 3
        finally:
            lib.usdm_pose_writer_close(poses)
            lib.usdm_column_writer_close(column)
    finally:
        lib.usdm_stage_close(stage)
    invalid = directory / "invalid.usda"
    invalid.write_text("""#usda 1.0
def Mesh "Bad" {
 point3f[] points = [(0,0,0)]
 int[] faceVertexCounts = [3]
 int[] faceVertexIndices = [0,1,2]
}
""")
    stage = lib.usdm_stage_open(str(invalid).encode(), 0)
    assert stage
    try:
        assert lib.usdm_mesh_snapshot(stage, b"/Bad", 0, 1) == 0
    finally:
        lib.usdm_stage_close(stage)


def main() -> None:
    api_report = check_api()
    check_reference()
    library = build(native_tests=True)
    subprocess.run([str(BUILD / "native" / "diagnostic_ownership")], check=True)
    with (
        ThreadPoolExecutor(1) as background,
        tempfile.TemporaryDirectory(prefix="acceptance-", dir=BUILD) as temp,
    ):
        coverage = background.submit(check_coverage)
        directory = Path(temp)
        # Author only copies of fixtures: tests must not dirty source assets.
        for item in (ROOT / "tests" / "fixtures").glob("*.usda"):
            shutil.copy2(item, directory / item.name)
        fixture = directory / "composed.usda"
        contracts = directory / "contracts"
        require_compile(ROOT / "tests/integration/contracts.mojo", contracts, ROOT / "src")
        subprocess.run(
            [
                str(contracts),
                str(fixture),
                str(directory / "saved.usda"),
                str(directory / "scene.usdc"),
            ],
            check=True,
        )
        # Open Mojo-authored files with the reference SDK, in a separate process runtime.
        authored = Usd.Stage.Open(str(directory / "saved.usda"))
        saved = authored.GetPrimAtPath("/Saved")
        assert saved.GetAttribute("label").Get() == "Grüße 🔥"
        assert saved.GetAttribute("gain").Get(1) == 9.0
        exported = Usd.Stage.Open(str(directory / "scene.usdc"))
        assert exported.GetPrimAtPath("/World/Robot/Triangle")
        root = Usd.Stage.Open(str(fixture))
        assert (
            root.GetRootLayer()
            .GetPrimAtPath("/World/Robot")
            .referenceList.prependedItems
        )
        require_compile(ROOT / "tests/unit/errors.mojo", directory / "errors", ROOT / "src")
        subprocess.run(
            [str(directory / "errors"), str(fixture), str(directory)], check=True
        )
        require_compile(
            ROOT / "tests/integration/mesh_snapshot.mojo", directory / "snapshot", ROOT / "src"
        )
        subprocess.run(
            [str(directory / "snapshot"), str(fixture), str(directory / "empty.usda")],
            check=True,
        )
        for name in ("escape", "mutation", "move", "copy"):
            require_rejection(
                ROOT / f"tests/compile_fail/reject_snapshot_{name}.mojo",
                directory / "rejected",
                ROOT / "src",
                diagnostics=(
                    "origin",
                    "lifetime",
                    "mutable",
                    "immutable",
                    "move",
                    "uninitialized",
                    "copy",
                    "mutation",
                ),
            )
        for name in (
            "scene_escape",
            "scene_move",
            "image_escape",
            "array_escape",
            "array_move",
            "spline_copy",
            "mesh_batch_escape",
            "articulation_escape",
            "asset_batch_escape",
        ):
            require_rejection(
                ROOT / f"tests/compile_fail/reject_{name}.mojo",
                directory / "rejected",
                ROOT / "src",
                diagnostics=("origin", "lifetime", "move", "uninitialized", "copy"),
            )
        probe = directory / "probe"
        require_compile(ROOT / "tests/reference/probe.mojo", probe, ROOT / "src")
        comparisons = sdk_comparison(probe, fixture)
        abi_boundaries(library, fixture, directory)
        require_rejection(
            ROOT / "tests/compile_fail/reject_stage_copy.mojo",
            directory / "invalid-copy",
            ROOT / "src",
            diagnostics=("copy",),
        )
        # Consumer sees only the precompiled artifact, with no source import path.
        packages = directory / "packages"
        packages.mkdir()
        subprocess.run(
            [
                "mojo",
                "precompile",
                "--Werror",
                str(ROOT / "src" / "usd_mojo"),
                "-o",
                str(packages / "usd_mojo.mojoc"),
            ],
            check=True,
        )
        require_compile(
            ROOT / "tests/integration/contracts.mojo", directory / "packaged", packages
        )
        subprocess.run(
            [
                str(directory / "packaged"),
                str(fixture),
                str(directory / "packaged.usda"),
                str(directory / "packaged.usdc"),
            ],
            check=True,
        )
        require_compile(
            ROOT / "examples" / "inspect.mojo", directory / "inspect", packages
        )
        subprocess.run([str(directory / "inspect"), str(fixture)], check=True)
        require_compile(
            ROOT / "tests/integration/physics_contracts.mojo", directory / "physics", packages
        )
        subprocess.run([str(directory / "physics"), str(directory)], check=True)
        search = directory / "import-search"
        search.mkdir()
        (search / "searched.usda").write_text("#usda 1.0\n")
        (directory / "tiles").mkdir()
        (directory / "tiles/color.1002.png").touch()
        require_compile(
            ROOT / "tests/integration/import_checks.mojo", directory / "import-checks", packages
        )
        subprocess.run(
            [str(directory / "import-checks"), str(directory), str(search)], check=True
        )
        require_compile(
            ROOT / "tests/integration/authoring_contracts.mojo",
            directory / "authoring-contracts",
            packages,
        )
        authored_directory = directory / "authoring"
        shutil.copytree(ROOT / "tests/fixtures/plugin", authored_directory / "plugin")
        subprocess.run(
            [str(directory / "authoring-contracts"), str(authored_directory)], check=True
        )
        require_compile(
            ROOT / "tests/reference/physics_inventory.mojo", directory / "inventory", packages
        )
        subprocess.run(
            [
                str(directory / "inventory"),
                str(ROOT / "tests/fixtures/physics_box.usda"),
                str(ROOT / "tests/fixtures/physics_inventory_instances.usda"),
            ],
            check=True,
        )
        require_compile(
            ROOT / "tests/unit/geometry_kernels.mojo",
            directory / "geometry-kernels",
            packages,
        )
        subprocess.run([str(directory / "geometry-kernels"), str(fixture)], check=True)
        require_compile(
            ROOT / "tests/integration/scene_batches.mojo", directory / "scene-batches", packages
        )
        subprocess.run(
            [
                str(directory / "scene-batches"),
                str(ROOT / "tests/fixtures/runtime_instances.usda"),
                str(ROOT / "tests/fixtures/batched_scene.usda"),
                str(ROOT / "tests/fixtures/surface_types.usda"),
            ],
            check=True,
        )
        require_compile(ROOT / "tests/reference/scene_batch_corpus.mojo", directory / "surface-reference", packages)
        compare_mesh(directory / "surface-reference", ROOT / "tests/fixtures/surface_types.usda", "/Inherited")
        value_report = check_values(directory, require_compile, ROOT, packages, library)
        physics_snapshot_report = check_physics_snapshot(
            ROOT, directory, require_compile, packages
        )
        require_compile(
            ROOT / "tests/integration/runtime_cache.mojo", directory / "runtime-cache", packages
        )
        subprocess.run(
            [
                str(directory / "runtime-cache"),
                str(ROOT / "tests/fixtures/runtime_instances.usda"),
                str(ROOT / "tests/fixtures/material_consumers.usda"),
            ],
            check=True,
        )
        simulation_report = check_simulation(
            directory, require_compile, ROOT, packages
        )
        graphics_report = check_graphics(directory, require_compile, ROOT, packages)
        information_report = check_information(
            directory, require_compile, ROOT, packages
        )
        expansion_report = check_expansion(directory, require_compile, ROOT, packages)
        maturity_report = check_maturity(
            directory, require_compile, ROOT, packages, library
        )
        catalog_report = check_catalog(directory, require_compile, packages, library)
        spline_report = check_splines(directory, require_compile, packages)
        coverage_report = coverage.result()
    report = {
        "status": "passed",
        "api": api_report,
        "api_coverage": coverage_report,
        "typed_values": value_report,
        "physics_snapshot": physics_snapshot_report,
        "simulation": simulation_report,
        "graphics": graphics_report,
        "general_information": information_report,
        "scene_expansion": expansion_report,
        "authoring_streaming_validation": maturity_report,
        "sdk_type_catalog": catalog_report,
        "splines": spline_report,
        "platform": platform.platform(),
        "machine": platform.machine(),
        "mojo": subprocess.check_output(["mojo", "--version"], text=True).strip(),
        "openusd": pins()["openusd"],
        "sdk_comparison_rows": comparisons,
        "source_sha256": source_hash(ROOT),
        "bridge_sha256": hashlib.sha256(library.read_bytes()).hexdigest(),
        "source_hash_scope": SCOPE,
        "groups": [
            "composition-and-variants",
            "time-interpolation",
            "owned-mesh-and-move-only-stage",
            "typed-attribute-errors",
            "stable-error-categories-and-recovery",
            "owned-snapshot-and-immutable-tracked-views",
            "snapshot-escape-move-copy-mutation-rejection",
            "usda-usdc-roundtrips",
            "c-abi-buffer-boundaries",
            "sdk-diagnostic-owner-cleanup",
            "every-public-function-is-tested",
            "invalid-topology",
            "copy-rejection",
            "precompiled-consumer",
            "documented-example",
            "typed-numeric-values",
            "physics-schema-and-materials",
            "joint-relationships-and-drives",
            "distance-and-mass-units",
            "all-basic-types-and-arrays",
            "exact-64-bit-integers",
            "reference-and-sublayer-authoring",
            "variant-edit-targets",
            "primvars-normals-materials-camera",
            "api-schema-authoring",
            "unregistered-schemas-physics-issues-layer-dependencies",
        ],
    }
    (BUILD / "verification.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
