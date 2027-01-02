# USD Mojo binary archive

The archive contains `usd_mojo`, the OpenUSD bridge and `usd-mojo-build`. Activate the matching Mojo and OpenUSD environment listed in `manifest.json` and unpack the archive as `vendor/usd-mojo`.

From your project directory:

```sh
mkdir -p bin
vendor/usd-mojo/usd-mojo-build consumer.mojo -o bin/consumer
./bin/consumer scene.usda
```

Use the [source checkout's Pixi environment](https://github.com/henlamp/usd-mojo) for the toolkit, or select your SDK with `--sdk-prefix` or `USD_MOJO_SDK_PREFIX`. Keep the matching SDK available when relocating the executable. The Conda SDK uses its matching CPython shared library.

| Archive | Build option |
| --- | --- |
| Core | none |
| `-imaging` | `--imaging` |
| `-materialx` | `--materialx --materialx-prefix PATH` (MaterialX 1.39.5) |

For Hydra with MaterialX, also pass the matching `--sdk-prefix`. The launcher verifies SDK identity and archive contents.

[API guide](docs/API.md) · [Tests](docs/VALIDATION.md) · [Benchmarks](docs/BENCHMARKS.md)

[MIT](LICENSE) for the library and bridge. [SDK and third-party notices](THIRD_PARTY_NOTICES.md) · [OpenUSD license](licenses/OpenUSD-LICENSE.txt) · [OpenUSD notices](licenses/OpenUSD-NOTICE.txt)

MAX® and Mojo® are trademarks of Modular, Inc. used under license.
