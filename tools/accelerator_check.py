"""Optional MAX-enabled source/installed geometry check and opt-in benchmarks."""

import argparse
import subprocess
import tempfile
from pathlib import Path

from build import BUILD, ROOT, build, require_compile
from package import package
from pxr import Gf, Usd, UsdGeom


def check_consumers(work, imports, accelerators, *, bridge=None, benchmark=False):
    cases = (
        ("gpu_geometry", ["composed.usda"], ["--benchmark"] if benchmark else []),
        ("gpu_scene_buffers", ["runtime_instances.usda", "batched_scene.usda", "surface_types.usda"], []),
    )
    for name, fixtures, flags in cases:
        binary = work / name
        require_compile(
            ROOT / "tests/integration" / f"{name}.mojo",
            binary,
            imports,
            bridge=bridge,
            extra_flags=("-I", str(accelerators)),
        )
        subprocess.run(
            [
                str(binary),
                *(str(ROOT / "tests/fixtures" / fixture) for fixture in fixtures),
                *flags,
            ],
            check=True,
        )


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--benchmark", action="store_true")
    args = parser.parse_args()
    build()
    with tempfile.TemporaryDirectory(prefix="accelerator-", dir=BUILD) as temporary:
        work = Path(temporary)
        check_consumers(
            work, ROOT / "src", ROOT / "accelerators", benchmark=args.benchmark
        )
        if args.benchmark:
            hierarchy = work / "hierarchy.usda"
            stage = Usd.Stage.CreateNew(str(hierarchy))
            UsdGeom.Xform.Define(stage, "/World")
            for group in range(64):
                root = f"/World/G{group}"
                UsdGeom.Xform.Define(stage, root).AddTranslateOp().Set(
                    Gf.Vec3d(group, 0, 0)
                )
                for node in range(32):
                    UsdGeom.Xform.Define(stage, f"{root}/P{node}").AddTranslateOp().Set(
                        Gf.Vec3d(node, 1, 2)
                    )
            stage.GetRootLayer().Save()
            require_compile(
                ROOT / "benchmarks/world_transforms.mojo",
                work / "world-transforms",
                ROOT / "src",
            )
            subprocess.run([str(work / "world-transforms"), str(hierarchy)], check=True)
            mesh_scene = work / "mesh-batches.usda"
            stage = Usd.Stage.CreateNew(str(mesh_scene))
            UsdGeom.Xform.Define(stage, "/World")
            points = [Gf.Vec3f(x, y, 0) for y in range(32) for x in range(32)]
            counts = [4] * (31 * 31)
            indices = [
                i
                for y in range(31)
                for x in range(31)
                for i in (
                    y * 32 + x,
                    y * 32 + x + 1,
                    (y + 1) * 32 + x + 1,
                    (y + 1) * 32 + x,
                )
            ]
            for index in range(128):
                mesh = UsdGeom.Mesh.Define(stage, f"/World/M{index}")
                mesh.CreatePointsAttr(points)
                mesh.CreateFaceVertexCountsAttr(counts)
                mesh.CreateFaceVertexIndicesAttr(indices)
                mesh.AddTranslateOp().Set(Gf.Vec3d(index, 0, 0))
            stage.GetRootLayer().Save()
            require_compile(
                ROOT / "benchmarks/scene_batches.mojo",
                work / "mesh-batches",
                ROOT / "src",
                extra_flags=("-I", str(ROOT / "accelerators")),
            )
            subprocess.run([str(work / "mesh-batches"), str(mesh_scene)], check=True)
        installed = package()
        check_consumers(
            work,
            installed / "include",
            installed / "accelerators",
            bridge=installed / "lib",
        )


if __name__ == "__main__":
    main()
