# usd-mojo

OpenUSD scene access from Mojo through the official C++ SDK: composition,
typed values, animation, meshes, transforms, materials, cameras and physics
schema data. Returned values own their storage; mesh snapshots offer borrowed views.

## Install

With [Pixi](https://pixi.sh):

```sh
pixi init my-project
cd my-project
pixi workspace channel add https://repo.prefix.dev/modular-community https://conda.modular.com/max
pixi add usd-mojo
```

Save as `example.mojo` and provide a scene containing `/World/Mesh`:

```mojo
from usd_mojo import Stage

def main() raises:
    var stage = Stage("scene.usda")
    var mesh = stage.mesh("/World/Mesh")
    print(mesh.point_count(), mesh.face_count())
```

```sh
pixi run usd-mojo-build example.mojo -o example
pixi run ./example
```

Version 0.2.0 uses Mojo 1.2.0 and OpenUSD 26.08 on macOS ARM64 and Linux
x86-64. Packages are also available on [Releases](https://github.com/henlamp/usd-mojo/releases/tag/v0.2.0).
The SDK is a native dependency; the Mojo API makes no Python calls.
Development 0.3.0 extends schema introspection, batched snapshots, physics and Hydra.

Stages are move-only and cannot be accessed concurrently. Values retain USD units
and conventions. Physics execution is outside the library; subdivision baking
uses OpenSubdiv. The SDK resolves assets and plugins; scenes are not sandboxed.

[API](docs/API.md) · [Compatibility](docs/COMPATIBILITY.md) ·
[Checks](docs/VALIDATION.md) · [Benchmarks](docs/BENCHMARKS.md).
From source: `pixi install --locked`, then `pixi run -e default check`;
see [development](CONTRIBUTING.md).

Library and bridge: [MIT](LICENSE). OpenUSD: TOST 1.0, with unchanged
[license](licenses/OpenUSD-LICENSE.txt) and [notices](licenses/OpenUSD-NOTICE.txt).
See [dependencies](THIRD_PARTY_NOTICES.md).
