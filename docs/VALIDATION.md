# Tests

Run native acceptance with the locked environment and the reference assets:

```sh
pixi install --locked
pixi run --locked python tools/corpus.py .local/corpus --fetch
pixi run --locked acceptance --execution-kind native --corpus .local/corpus
```

Acceptance exercises composition, geometry, animation, physics schemas, installed consumers and malformed input. Reports go to `.build`. For infrastructure tests alone, run `pixi run --locked python tests/unit`.

The corpus verifies source hashes and retains notices for the [YAM robot](https://github.com/ARISE-Initiative/yamlab/tree/ec0455d2b4ce35f21fc126418ea5e74ac567133d) and [Kenney vehicles](https://github.com/usd-wg/assets/tree/091bb5c6f8eb665ad4cf9d6c10025cecc07eda88/full_assets/Vehicles). YAM has 36 recorded upstream diagnostics, including missing shader types and `OmniPBR.mdl`. The assets stay outside the package.

## Optional backends

Run each script with `pixi run --locked python`:

| Script | Checks |
| --- | --- |
| `tools/imaging_check.py` | Hydra rendering and archive install |
| `tools/render_session_check.py` | Scene updates, typed AOVs and buffer reuse |
| `tools/accelerator_check.py --benchmark` | MAX CPU/GPU parity and device buffers |
| `tools/materialx_check.py --oracle-python PATH` | MaterialX GLSL/MSL parity and Metal pixels |
| `tools/hydra_materialx_check.py` | MaterialX import, USD binding and Storm pixels |
| `tools/surface_pipeline_check.py --oracle-python PATH` | Material edits, textures and shaders |

For MaterialX use `USD_MOJO_MATERIALX_PREFIX`. Hydra with MaterialX also needs `USD_MOJO_SDK_PREFIX`. For Linux GL checks set `USD_MOJO_TEST_GL_CONTEXT=1`. For NVIDIA on WSLg set `GALLIUM_DRIVER=d3d12` and `USD_MOJO_EXPECT_GPU=NVIDIA`. Direct MaterialX texture-space readback requires Metal. [SDK setup](API.md#optional-materialx)

[Benchmarks](BENCHMARKS.md) · [Recorded CPU and package results](https://github.com/henlamp/usd-mojo/blob/v0.2.0/docs/evidence/020-candidate.json) · [Recorded rendering results](https://github.com/henlamp/usd-mojo/blob/v0.2.0/docs/evidence/020-render-session.json)
