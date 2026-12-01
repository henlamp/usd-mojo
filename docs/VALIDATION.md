# Validation

The [qualification record](https://github.com/henlamp/usd-mojo/blob/main/docs/evidence/020-candidate.json)
identifies the tested source, native platform/compiler runs and packages.
Mojo 1.2.0 passed macOS ARM64 and Linux x86-64 acceptance, plus
Metal/NVIDIA rendering checks. Conda build `mojo120_18` passed fresh Pixi
installation on both platforms. Records retain their source and receipt hashes.

Development source `1f0854b` passed native Apple M4 Pro and Linux x86-64 checks.
YAM (118 meshes, 563,368 points, 12 bodies and 12 joints) and the sedan
(5 meshes, 698 points) matched the SDK. Fresh Conda installs, CUDA device buffers
and NVIDIA Hydra/MaterialX passed. Requalify the exact release source.

Run CPU acceptance with the pinned compiler and the external corpus:

```sh
pixi install --locked
pixi run --locked python tools/corpus.py .local/corpus --fetch
pixi run --locked acceptance --execution-kind native --corpus .local/corpus
pixi run --locked python tests/release_cache.py
pixi run --locked python tests/update.py
```

Acceptance includes API/ownership checks, schema and value roundtrips in
USDA/USDC/USDZ, SDK geometry and animation references, malformed inputs, installed
consumers, relocation and benchmarks. Composition fixtures combine time-offset
references, LOD variants, payloads and overrides with animated points and indexed
face-varying attributes. Skinning covers neutral, animated and invalid weights.
The release gate verifies report, artifact and log hashes on both native platforms;
emulation does not qualify.

Installed consumers use pinned [YAM robot](https://github.com/ARISE-Initiative/yamlab/tree/ec0455d2b4ce35f21fc126418ea5e74ac567133d)
and [RYStorm/Kenney vehicle](https://github.com/usd-wg/assets/tree/091bb5c6f8eb665ad4cf9d6c10025cecc07eda88/full_assets/Vehicles) assets.
The fetcher verifies hashes and retains notices; assets stay outside packages.
The installed workload check compares packed meshes and articulation connectivity
with the SDK as part of release acceptance.
Tests author stronger overlays and compare reopened files with the SDK.
YAM retains 36 known SDK findings: five inertia errors, 30 missing shader-registry
types and missing `OmniPBR.mdl`. USDZ rejects unresolved dependencies; flattening
rejects unregistered metadata, while layer export preserves those opinions.

Workloads measure forty open/edit/snapshot/save/close cycles after ten warmups;
`tools/workloads_check.py --corpus .local/corpus --rounds 1000` extends the run.
The [lifetime profile](https://github.com/henlamp/usd-mojo/blob/v0.2.0/docs/evidence/020-memory-profile.json)
compares six SDK/C ABI paths over 2,000 cycles. These are bounded measurements.
Fresh Pixi checks verify the installed artifact hash. Local dependency caches are
shared; remote-channel retries isolate caches and invalidate stale success receipts.

Optional checks, run after `pixi run --locked python`:

| Script | Coverage |
| --- | --- |
| `tools/imaging_check.py` | Cube silhouette, color/transparency and installed imaging archive. |
| `tools/render_session_check.py` | Camera/time/scene updates, clipping, typed AOVs, ID decoding, caller-buffer reuse and retained owners. |
| `tools/scene_batch_corpus_check.py --corpus .local/corpus` | Pinned YAM and sedan geometry, SDK surface counts, and fixed-base articulation hierarchy/endpoints. |
| `tools/accelerator_check.py --benchmark` | Optional MAX-enabled compiler, CPU/GPU affine parity, typed mesh and articulation device buffers, transform refresh, serial/parallel mesh capture and the installed source extension. |
| `tools/materialx_check.py --oracle-python PATH` | GLSL/MSL parity with an independent MaterialX 1.39.5 interpreter; actual Metal gradient/edit pixels and installed archive. |
| `tools/hydra_materialx_check.py` | MaterialX file-format import, USD reference/binding, Storm colors, material-interface edits and installed archive. |
| `tools/surface_pipeline_check.py --oracle-python PATH` | Lit standard surface, color/roughness edits, opacity, image/UV edits, missing-texture rejection, independent GLSL/MSL and installed archive. |

MaterialX checks require `USD_MOJO_MATERIALX_PREFIX`; the Hydra MaterialX check
also requires the separate `USD_MOJO_SDK_PREFIX`. See [SDK setup](API.md#optional-materialx).
[Rendering evidence](https://github.com/henlamp/usd-mojo/blob/main/docs/evidence/020-render-session.json)
and [MaterialX evidence](https://github.com/henlamp/usd-mojo/blob/main/docs/evidence/020-materialx.json)
bind compiler runs to logs, pixels and samples. The pinned unlit-uniform patch
and optional SDK identity are recorded; the unpatched failure remains in diagnostics.

Stored Apple/Metal and NVIDIA/WSLg records cover Mojo 1.2.0 and installed
archives at their recorded sources. Linux uses `USD_MOJO_TEST_GL_CONTEXT=1`; on WSLg also set
`GALLIUM_DRIVER=d3d12` and `USD_MOJO_EXPECT_GPU=NVIDIA`. Reports record the active
Hgi API/plugin and compare source with installed backends. Native boundary checks
run outside the Python reference SDK process. Direct MaterialX texture-space
readback requires Metal.

Results apply to the recorded SDKs, drivers, assets and bounded workloads. The
glibc symbol-floor check is distinct from runtime execution.
