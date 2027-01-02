# USD Mojo

Read and edit composed OpenUSD scenes from Mojo. Use typed snapshots for bulk geometry and physics data.

## Install

In a new directory, save this as `pixi.toml`.

```toml
[workspace]
name = "usd-demo"
channels = ["https://repo.prefix.dev/modular-community", "https://conda.modular.com/max", "conda-forge"]
platforms = [
  { name = "apple-silicon", platform = "osx-arm64", macos = "13.0" },
  { name = "linux-x86", platform = "linux-64", glibc = "2.28" },
]

[dependencies]
usd-mojo = "*"
```

```sh
pixi install
```

## Use

Save this program as `example.mojo`.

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

## More

[Guide](docs/API.md) · [API reference](docs/REFERENCE.md) · [Platforms](docs/COMPATIBILITY.md) · [Tests](docs/VALIDATION.md) · [Benchmarks](docs/BENCHMARKS.md)

[MIT](LICENSE) for the Mojo library and bridge. [OpenUSD and other SDK notices](THIRD_PARTY_NOTICES.md)

MAX® and Mojo® are trademarks of Modular, Inc. used under license.
