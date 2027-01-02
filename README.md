# usd-mojo

OpenUSD scene access from Mojo through the C++ SDK. Read and author composed
scenes, animation, geometry, materials and physics schemas. Batched snapshots
provide typed access to scene data; Hydra and MaterialX are optional.

## Install

```sh
pixi init my-project
cd my-project
pixi workspace channel add https://repo.prefix.dev/modular-community https://conda.modular.com/max
pixi add usd-mojo
```

## Example

Save as `example.mojo` to create a USD scene:

```mojo
from usd_mojo import Stage

def main() raises:
    var stage = Stage("scene.usda", create=True)
    stage.define_prim("/World", "Xform")
    stage.define_prim("/World/Cube", "Cube")
    stage.save()
    print(stage.prim_paths())
```

```sh
pixi run usd-mojo-build example.mojo -o example
pixi run ./example
```

`usd-mojo-build` runs its package validation and compiler invocation in Mojo.
The OpenUSD SDK retains its own runtime dependencies.

To open an existing scene, omit `create=True`.

Version 0.4.1 targets Mojo 1.3.0 and OpenUSD 26.08 on macOS ARM64 and Linux x86-64.
The SDK resolves assets and plugins; untrusted scenes need process isolation.
Physics simulation is outside the library. Stages are move-only and must not
be accessed concurrently.

[Guide](docs/API.md) · [API](docs/REFERENCE.md) ·
[Compatibility](docs/COMPATIBILITY.md) ·
[Tests](docs/VALIDATION.md) · [Benchmarks](docs/BENCHMARKS.md).

[MIT](LICENSE). OpenUSD and other SDK dependencies retain their own licenses;
see [third-party notices](THIRD_PARTY_NOTICES.md).

MAX® and Mojo® are trademarks of Modular, Inc. used under license.
