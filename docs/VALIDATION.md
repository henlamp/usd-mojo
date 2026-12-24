# Validation

Run CPU acceptance with the pinned compiler and the external corpus:

```sh
pixi install --locked
pixi run --locked python tools/corpus.py .local/corpus --fetch
pixi run --locked acceptance --execution-kind native --corpus .local/corpus
```

Acceptance includes API/ownership, USD roundtrips and composition, independent
SDK geometry/animation references, malformed inputs, relocation, installed
consumers and benchmarks. Run `pixi run --locked python tests/unit` for
the infrastructure suite alone. Reports live in `.build`; previous receipts are
archived before reruns. The release gate requires matching native macOS and Linux
artifact and log hashes, not emulated results.

Installed consumers use pinned [YAM robot](https://github.com/ARISE-Initiative/yamlab/tree/ec0455d2b4ce35f21fc126418ea5e74ac567133d)
and [RYStorm/Kenney vehicle](https://github.com/usd-wg/assets/tree/091bb5c6f8eb665ad4cf9d6c10025cecc07eda88/full_assets/Vehicles) assets.
The fetcher verifies hashes and retains notices; assets stay outside packages.
The installed workload check compares packed meshes and articulation connectivity
with the SDK; authored overlays are checked after reopening.
YAM retains 36 known SDK findings: five inertia errors, 30 missing shader-registry
types and missing `OmniPBR.mdl`. USDZ rejects unresolved dependencies; flattening
rejects unregistered metadata, while layer export preserves those opinions.

Workloads use forty measured cycles after ten warmups; use `--rounds 1000`
in `tools/workloads_check.py` for longer runs. See the [lifetime profile](https://github.com/henlamp/usd-mojo/blob/v0.2.0/docs/evidence/020-memory-profile.json).

Optional checks (`pixi run --locked python SCRIPT`):

| Script | Coverage |
| --- | --- |
| `tools/imaging_check.py` | Cube silhouette, color/transparency and installed imaging archive. |
| `tools/render_session_check.py` | Camera/time/scene updates, clipping, typed AOVs, ID decoding, caller-buffer reuse and retained owners. |
| `tools/scene_batch_corpus_check.py --corpus .local/corpus` | Pinned YAM and sedan geometry, SDK surface counts, fixed-base articulation hierarchy/endpoints, and physics issues against an independent scan. |
| `tools/accelerator_check.py --benchmark` | Optional MAX-enabled compiler, CPU/GPU affine parity, typed mesh and articulation device buffers, transform refresh, serial/parallel mesh capture and the installed source extension. |
| `tools/materialx_check.py --oracle-python PATH` | GLSL/MSL parity with an independent MaterialX 1.39.5 interpreter; actual Metal gradient/edit pixels and installed archive. |
| `tools/hydra_materialx_check.py` | MaterialX file-format import, USD reference/binding, Storm colors, material-interface edits and installed archive. |
| `tools/surface_pipeline_check.py --oracle-python PATH` | Lit standard surface, color/roughness edits, opacity, image/UV edits, missing-texture rejection, independent GLSL/MSL and installed archive. |

MaterialX checks require `USD_MOJO_MATERIALX_PREFIX`; the Hydra MaterialX check
also requires the separate `USD_MOJO_SDK_PREFIX`. See [SDK setup](API.md#optional-materialx).
Linux uses `USD_MOJO_TEST_GL_CONTEXT=1`; on WSLg also set
`GALLIUM_DRIVER=d3d12` and `USD_MOJO_EXPECT_GPU=NVIDIA`. Reports record the active
Hgi API/plugin and compare source with installed backends. Native boundary checks
run outside the Python reference SDK process. Direct MaterialX texture-space
readback requires Metal.

Historical [CPU/package](https://github.com/henlamp/usd-mojo/blob/v0.2.0/docs/evidence/020-candidate.json),
[rendering](https://github.com/henlamp/usd-mojo/blob/v0.2.0/docs/evidence/020-render-session.json)
and [MaterialX](https://github.com/henlamp/usd-mojo/blob/v0.2.0/docs/evidence/020-materialx.json) receipts qualify their recorded sources
and drivers. `1f0854b` passed native macOS/Linux, YAM (118 meshes, 563,368 points,
12 bodies and joints), sedan (5 meshes, 698 points), fresh Conda installs, CUDA
buffers and NVIDIA Hydra/MaterialX. The unpatched MaterialX failure remains in
diagnostics. Requalify the exact release source; a glibc symbol-floor check is not execution.
