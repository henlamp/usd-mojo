# Changelog

## Unreleased

- `applied_schemas`, `has_schema` and `closest_schema` include authored API schemas
  that are not registered, such as PhysX and Newton schemas.
- `PhysicsSnapshot.issues` reports unknown axes, zero quaternions and joints to
  missing prims, which the SDK parser reinterprets silently.
- `PhysicsSnapshot` returns false for an unauthored `invertFilteredGroups` instead of
  an uninitialized value.
- `layer_dependencies` lists what one layer file refers to without opening a stage.

## 0.3.0 — 2026-12-02

- SDK physics inventory and descriptors, gravity defaults, collision topology,
  joint frames, limits, drives and rooted articulation arrays.
- Schema registry definitions, typed fallbacks and resolved schema batches.
- Batched transform evaluation and authoring; generation-tracked invalidation
  for independent runtime caches, with full rebuild after history overflow.
- Instance-aware mesh batches with indexed normals and UVs, parallel capture,
  OpenSubdiv triangle baking and bounded asset preloading.
- CPU Float64 SIMD transforms and optional MAX Float32 device-buffer owners.
- Optional Hydra AOV selection, typed readback and ID decoding, metric depth,
  segmentation, borrowed textures and multi-camera RGB-D with calibration.

## 0.2.0 — 2026-11-06

- Default compiler and compiled packages use stable Mojo 1.2.0.
- Linux x86-64 packages alongside macOS ARM64; the reviewed 0.1 source API remains.
- Layer/session editing, mapped targets, namespace edits, metadata/list operations,
  composition arcs, variants, masks, load rules and resolver contexts.
- Batched attribute edits, typed numeric array views/writes, owned scene/schema
  snapshots and bounded change notices.
- Registered value/schema catalogs, PathExpression values, splines, skeletons,
  skinning, blend shapes, clips and shader graphs. Missing or blocked weights
  remain neutral; malformed weight arrays are rejected.
- Atomic USDZ packaging preserves empty asset-array slots. Flattening rejects
  metadata that would be discarded; layer export retains the authored opinions.
- Optional persistent Hydra rendering and MaterialX documents, input edits,
  GLSL/MSL generation and Metal texture-space readback. Render sessions expose
  their actual Hgi API and plugin; rendering warnings fail explicitly.
- Shared native error categories and checked MaterialX file writes.

[Validation](docs/VALIDATION.md) records native checks, packages and limits.

## 0.1.0

Initial release: OpenUSD scene access, typed values and owned/borrowed mesh data.
