# Changelog

## 0.4.1

Include oneTBB notices in packages and label the changes to the OpenUSD source files.

## 0.4.0

- Upgraded compiler target and precompiled packages to Mojo 1.3.0.
- `applied_schemas`, `has_schema` and `closest_schema` include authored API schemas
  that are not registered, such as PhysX and Newton schemas.
- `PhysicsSnapshot(stage, check_issues=True).issues()` reports input that the SDK
  parser reinterprets or ignores silently: axes, joint targets, one-sided limits,
  drives, zero quaternions, negative gravity and inherited materials.
- `PhysicsSnapshot` returns false for an unauthored `invertFilteredGroups` instead of
  an uninitialized value.
- `layer_dependencies` lists what one layer file refers to without opening a stage.
- `AttributeColumn` reads one attribute of many prims as an array, with missing
  values marked, including vendor attributes without a registered schema.
  `find_prims` and `property_names` find the prims and what they author.
- `PoseWriter` and `ColumnWriter` write world poses and numeric state of many prims
  per call, live or as time samples.
- `InstancedPhysics` reads and writes rigid bodies and shapes of a `PointInstancer`.
  The SDK parser skips them, or reads a prototype outside the instancer as a single
  object; the issues `skipped_instancer` and `parsed_prototype` report this.
- `MeshBatch(..., include_materials=True)` returns materials per mesh and per face.
- `read_light`, `read_render_product` and `read_render_settings` read lights and
  render products. Light inputs with outdated names, which the SDK ignores, are listed.
- `RuntimeSceneCache` refreshes return immediately if nothing changed.
- `Value.as_bool`, `as_int`, `as_float` and `as_string` return one element and
  raise `type_mismatch` for any other type.
- `apply_schema(..., allow_unregistered=True)` authors schemas without a registered
  definition. Without it, an unknown name now raises `not_found` instead of
  `invalid_argument`.
- Every public type and function is documented; `docs/REFERENCE.md` lists them all.
- `examples/simulate.mojo` runs a simulation loop and records it in a separate layer.
- `examples/robot_scene.mojo` authors a robot with physics and reads it back.
- `Stage.set_float` accepts infinity, so that open joint limits can be written back.

New properties in namespaces that USD defines, such as `xformOp:`, `primvars:` and
`material:binding`, are no longer marked `custom`, like those from the SDK.

Fixed results that differed from the SDK:

- `ArticulationSnapshot` accepts loops closed by excluded joints, single bodies, and
  joints to static colliders or disabled bodies. An excluded joint no longer makes a
  floating robot look fixed.
- `RuntimeSceneCache` also marks material users inside instances, through mesh
  subsets, through `full`, `preview` and `physics` bindings and through shared networks.
- `Stage.transform` returns the right scale and rotation for scales below 1e-5 and no
  longer takes 32-bit rounding for shear.
- `set_metadata` converts to the registered type or raises `type_mismatch`, also if an
  integer would lose its fraction; a value of another type could be lost on saving.
- `set_values` maps path expressions through a reference edit target.
- `composition_arcs` lists only layers with an opinion about the prim.
- `Layer.field_names` and `Metadata(layer, key)` include unregistered fields.
- `Layer.remove_variant_set` also removes the name of the set.
- `skinned_points` supports meshes with blend shapes but no joint influences.
- `read_primvar` accepts blocked indices, and `validate_stage` blocked mass values.
- `validate_stage` reports an SDK validator that fails as `usd_mojo:SdkError` and
  keeps the other findings.
- `world_bounds` names an instancer whose prototype is missing.
- `export_usdz` works without hard links and after an interrupted export.

New errors instead of a silent wrong result: `Spline.author` if time samples would
hide the spline, `PhysicsSnapshot` for an include path without a prim and
`define_prim` for `/`. An attribute without a value now raises `not_found` instead of
`type_mismatch`.

Changed results, so that the typed readers agree with the SDK parser:

- `read_joint` reports `has_limits` for a revolute joint only if both sides are
  bounded. Read `lower_limit` and `upper_limit` to handle a one-sided limit.
- `read_material` and `read_collision` return zero friction without a physics
  material instead of 0.5. Check `specified` and choose the solver's default.
- `resolve_physics_scene` uses 9.81 m/s² for earth gravity instead of 9.80665.

The bridge ABI version is 4; a module and a bridge from different releases refuse to
work together.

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
