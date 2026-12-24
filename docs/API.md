# API guide

The [reference](REFERENCE.md) lists every type and function with its signature.

`Stage` is a move-only SDK owner; public throwing operations raise `UsdError`.
Returned lists, values and information snapshots own their storage and outlive the stage.
No stage may be accessed concurrently, including editing while taking snapshots.
Stages can share SDK layers: do not edit a shared layer concurrently with readers
on another stage. Raw bridge handles are private implementation details,
not a public API or a validation boundary for arbitrary
pointers. OpenUSD's installed resolver and plugins control file access.

| Access | Public methods |
| --- | --- |
| Lifecycle | `Stage(filename, create=False, load_payloads=True)`, `save`, `export` |
| Traversal | `prim_paths`, `instance_paths`, `all_prim_paths`, `prototype_paths`, `prim_info`, `prim_type` |
| Composition | `layer_identifiers`, `composition_errors`, `add_reference`, `add_sublayer`, `variant_sets`, `variant_names`, `variant_selection`, `select_variant`, `edit_variant`, `edit_root` |
| Payloads | `loadable_paths`, `loaded_paths`, `set_payload_loaded`, `add_payload`, `set_instanceable` |
| Values | `attribute_names`, `attribute_type`, `has_attribute`, `has_authored_value`, `read_value`, `set_value`, typed readers/writers |
| Assets | `asset_path(path, name, time=.default, index=0)` returns authored, evaluated, resolved paths |
| Time | `stage_info`, `set_time_range`, `time_samples`, `TimeCode.default`, `TimeCode.at(value)` |
| Metadata | `metadata_names`, `metadata_dictionary_keys`, `read_metadata` |
| Connections | `connections`, relationship names/targets and authoring |
| Geometry | `mesh`, `world_transform`, `transform`, `read_primvar`, `read_normals`, `read_camera`, `material_path` |
| Schemas | `applied_schemas`, `has_schema`, `closest_schema`, `apply_schema`, USD physics helpers |

`prim_paths` uses default SDK traversal without instance proxies; `instance_paths`
expands proxies under that predicate. `all_prim_paths` uses SDK `TraverseAll`,
including inactive, abstract and undefined prims. These are composed prims, not
raw layer specs. Prototype paths and anonymous layer identifiers are transient
SDK identities. An unloaded payload can omit descendants and affect traversal.

`applied_schemas`, `has_schema` and `closest_schema` include authored `apiSchemas`
names without a registered schema, such as PhysX or Newton schemas whose plugin is
not installed. These names follow the registered ones and carry no property
definitions; `schema_types` lists what is registered. `apply_schema` rejects such
a name with `not_found`, because it may be misspelled. Pass
`allow_unregistered=True` to author it anyway.

`read_value`, metadata and snapshots return a `Value`. For one element use
`as_bool`, `as_int`, `as_float` or `as_string`; a different type raises
`type_mismatch` instead of being converted. Vectors, matrices and arrays stay in
`numbers`, `integers`, `unsigned_integers` (also for `bool[]`) and `texts`:

```mojo
var enabled = stage.read_value("/World/Box", "physics:rigidBodyEnabled").as_bool()
var points = stage.read_value("/World/Mesh", "points").numbers.copy()
```

`asset_path` resolves in the composed attribute's layer context. Empty evaluated
or resolved strings are preserved: they do not mean the authored string was empty.
Unresolved composition arcs are available through `composition_errors`; resolver
warnings do not necessarily make stage opening fail.

Metadata uses an empty path for stage metadata and an empty attribute for prim
metadata. `dictionary="nested:key"` follows SDK dictionary-key semantics.
`read_metadata` returns a supported base-type leaf; whole dictionaries and
list-op/path metadata outside that value model raise explicit errors. Enumerate
keys, then read leaves. This is intentionally an explicit subset of SDK metadata.

`read_primvar` retains values, indices, interpolation, element size and the
unauthored value index; it does not flatten or apply inheritance. SDK interpolation
fallbacks are respected. Mesh snapshots validate polygon topology and finite
points. They do not evaluate subdivision, triangulate, convert units, or create
renderer/solver buffers. Applications can access additional USD properties via
`read_value`, including orientation and subdivision metadata authored as attributes.

Floats can retain NaN/Inf in general values; mesh points and time codes reject
non-finite inputs. Signed/unsigned 64-bit integers never pass through floating
storage. UTF8 text containing embedded NUL raises an error rather than truncating.
Matrices use USD row-vector conventions, with translation at offsets 12–14.

`save` persists the root layer; `save_layers` uses the SDK's contributing-layer
save operation, with session layers explicitly selected. `export` flattens the
composed stage. Physics execution and subdivision evaluation are application concerns.
Flattened exports and frozen snapshots reject unregistered metadata that the SDK
would discard. Register its schema plugin before opening, or use `Layer.export`
to retain the original opinions. A population mask may exclude unrelated objects.

## Scene operations

| Area | API and semantics |
| --- | --- |
| Layers | `Layer(filename, create=True)`, `Layer(stage, session=True)`, `Layer.anonymous()`, content/export/save, sublayer paths and time offsets. Layers share SDK identity. `replace_content` parses separately before replacing content. |
| Editing | `EditTarget(stage, layer, reference_prim=...)` retains the SDK mapping; applying it to another stage fails. Ambiguous reference mappings are rejected. `NamespaceEditor` preflights prim/property edits and accepts explicitly registered dependent stages. Only composed, loaded dependencies are visible. |
| Metadata | `Metadata` owns dictionaries, exact base values and opaque SDK values. Child snapshots are independent. Path/token/string list operations and references/payloads retain explicit/prepend/append/delete/add/order items and layer offsets. `set_metadata` authors composed-object metadata; `set_layer_field` edits raw Sdf opinions. Unsupported base conversions fail without discarding the opaque value. |
| Composition | Masked stage construction, population-mask expansion, `LoadRule`, layer muting, inherits/specializes and `composition_arcs`. `ResolverContext` retains default search paths or delegates context-string parsing to the active SDK resolver. `register_plugins` uses the SDK plugin registry. |
| Schemas | `SchemaSnapshot(stage, path, time)` owns all resolved attributes, missing/blocked-value names, forwarded relationship targets and authored connections. `schema_properties` inspects registered definitions. Applies to geometry, lights, render settings/products/vars, all standard physics schemas and installed plugin schemas. Custom value types outside `Value` raise `unsupported` on conversion. |
| Geometry | `visibility`, `purpose`, aligned `world_bounds`, flattened `inherited_primvar`. `instance_transforms` retains every PointInstancer slot; `instance_mask` supplies 0/1 visibility in the same order. Prototype transforms are optional. Curves, NURBS, subsets and subdivision properties are data access, not tessellation. |
| Shading | `bound_material` supports material purposes and SDK collection/inherited bindings. `shader_graph` captures reachable property connections for a render context, retaining cycles and unresolved sources. Node values come from schema snapshots; shaders are not evaluated by the core. |
| Animation | Joint order, skeleton-space transforms, skinning transforms and `skinned_points` use UsdSkel. Blend shapes, inbetweens and joint-order mapping precede skinning. Clip dictionaries preserve explicit and template definitions; value/time mapping is evaluated by the SDK. |
| Assets | `dependencies` distinguishes layers, assets and unresolved paths in the stage's resolver context. `layer_dependencies(filename)` lists the direct sublayers, references, payloads, assets and clip templates of one layer file without opening a stage or any dependency; an empty `resolved` marks a missing file. Pass the `ResolverContext` that will open the stage if it needs one. `export_usdz` uses UsdUtils, refuses unsaved edits, unresolved dependencies and existing destinations, and publishes the completed package atomically. Generated clip manifests are SDK caches. |
| Runtime handoff | `SceneSnapshot` freezes composed opinions, including the session and selected working set. `paths`, `types` and `prototypes` align with contiguous borrowed Float64 world matrices. `value` reads the frozen description; external asset bytes are not copied. `poll_changes` consumes bounded SDK notice paths; `all_dirty` requires a full refresh. GPU transfers belong to runtime adapters. |

`skinned_points` treats missing or blocked weights at the requested time as neutral.
Malformed authored arrays raise `invalid_data`.

The C ABI still delegates composition and schema evaluation to OpenUSD. These
additions do not claim feature parity with every SDK class or plugin.

Keep stages open across runtime updates and reuse a frozen snapshot until its
description changes. Capturing a new `SceneSnapshot` performs CPU-side SDK
flattening; it is not an incremental update or an allocation-free operation.
`RuntimeSceneCache` instead retains the stage and packed world matrices. Apply a
`ChangeSet` with `apply_changes` or use `refresh`. Each cache tracks its own
generation; polling the stage does not remove its retained change history.
If history was discarded after overflow, a lagging cache rebuilds.
Changed subtrees, animation time and material consumers produce dirty prim paths;
topology resync or notice overflow rebuilds the cache. Refresh mesh/schema data
only for dirty paths. With instance proxies enabled, `geometry_sources()` maps
mesh instances to shared prototype keys valid until a topology rebuild.
`set_local_matrices` authors complete local affine matrices in the current edit
target using a dedicated stronger matrix op; weaker ops and reset-stack flags
are preserved.

### Authoring and numeric streaming

`override_prim` and `create_class_prim` author `over`/`class` specs in the selected
edit target. `create_attribute`, value blocks, clearing values/samples, property
opinion removal and connection/relationship setters preserve weaker opinions
according to USD composition. Clearing an opinion and authoring an explicit empty
list have different effects. High/low representations are authored as variants
and payloads; the library does not generate simplified meshes.

`set_reference_opinions`, `set_payload_opinions`, `set_inherit_opinions` and
`set_specialize_opinions` author explicit/prepend/append/delete/add/order list
opinions in a `Layer`, creating local overs as needed. They replace the selected
field's list opinion. `clear_arc_opinions` reveals weaker opinions. Layer variant
removal edits local definitions; authored selections remain separate opinions.

`set_values(stage, List[AttributeEdit])` preflights paths, types and mappings before
writing. Root/identity-time batches use Sdf change blocks without calling Usd
inside the deferred-composition region. Mapped timelines, timecodes and path expressions use
Usd authoring to preserve these conversions and can emit multiple notices. Batches
are not rollback transactions for runtime allocation or SDK failures.
Relationship collisions in composed properties or hidden target-layer specs fail
before any writes.

`ArraySnapshot(stage, path, name, time).view[dtype]()` lends immutable packed
numeric components directly from owned SDK array storage. Integers retain their
width; vectors/matrices retain their component layout. Unsupported layouts fail
explicitly. Boolean views use UInt8 components containing 0/1. `set_array` copies
a compatible host span into SDK-owned storage once, without Float64 promotion.
Caller storage can be reused after return. SDK decoding,
small-array materialization and GPU uploads can still allocate or copy.

`Layer.export("scene.usdc")` preserves layer structure; `Stage.export` flattens it.
USDZ is read as a package. Editing through a stronger saved overlay and repackaging
to a new USDZ preserves the original archive; in-place ZIP editing is not exposed.
Packaging retains empty asset-array slots, including metadata and time samples.

### Physics

These ways to read physics differ in what they return:

| Use | For |
| --- | --- |
| `PhysicsSnapshot`, `ArticulationSnapshot` | Building a simulation. The SDK parser resolves bodies, frames, scales, limits and materials in one pass; add `check_issues=True` for foreign files. Default time only. |
| `read_joint`, `read_body`, `read_collision`, ... | Inspecting or editing single prims. Returns what is authored, at any time code. |
| `SchemaSnapshot`, `SchemaBatch` | Properties that no typed reader covers, such as plugin schemas. Fallbacks included, nothing interpreted. |
| `physics_inventory` | Finding out what a scene contains, without its values. |
| `AttributeColumn` | One attribute of many prims as an array, such as `physxJoint:maxJointVelocity`. Needs no registered schema. |
| `InstancedPhysics` | Bodies and shapes of a `PointInstancer`, which the SDK parser skips. |

`examples/robot_scene.mojo` authors a small robot with joints, drives and materials
and reads it back.

Do not mix parsed and authored frames: the parser scales local joint positions by
the body scale and moves a frame to the rigid body if the joint targets a prim
below it. The typed readers keep both as authored.

`physics_inventory(stage, include_instance_proxies=False)` returns one composed
working-set traversal of physics scenes, bodies, colliders, articulation roots
and joint paths, retaining USD stage units. It does not load payloads or flatten
instances by default. `read_physics_scene` and `read_collision` provide typed
scene gravity, collision flags, approximation and bound physics material.
`read_physics_scene` preserves USD gravity sentinels; `resolve_physics_scene`
normalizes the direction and resolves defaults (negative up axis and 9.81 m/s²
scaled by metersPerUnit, as in the SDK parser).
The fixed/revolute/prismatic reader remains compatible. Use `read_joint_frame`,
`read_spherical_joint`, `read_distance_joint` and `read_axis_limit` for common
frames, break limits, cone/distance limits and D6 axes. Unknown joint types are
listed separately rather than silently converted into supported constraints.
`PhysicsSnapshot` uses the official SDK physics parser once at default time.
`descriptors`, `field_names`, `value` and `links` expose resolved object frames,
shape parameters, articulated bodies/joints, drives, collision groups and
filtered pairs. Validity is explicit; invalid descriptors have no fields.
`PhysicsSnapshot(stage, check_issues=True)` also compares the input with the parser's
result. `issues` then reports authored input that the parser replaces or ignores
silently; without the option it raises. The descriptors keep the SDK's values.
Errors mark descriptors that contradict the input, warnings mark input without effect:

| Code | Severity | Parser result |
| --- | --- | --- |
| `unknown_axis` | error | X axis |
| `missing_joint_target` | error | Joint to the world, or to a remaining target |
| `multiple_joint_targets` | error | First target only |
| `one_sided_limit` | error | Disabled revolute or cone limit; the authored bounds remain in `limit.lower` and `limit.upper` |
| `unknown_drive_type` | error | Force drive |
| `ignored_material` | error | No material: the parser skips bound and inherited materials if the collider or mesh subset has no `MaterialBindingAPI`; `read_material` resolves them |
| `negative_gravity` | error | Literal negative magnitude instead of earth gravity; `resolve_physics_scene` resolves it |
| `skipped_instancer` | error | Nothing: the parser skips a `PointInstancer` and everything below it; `InstancedPhysics` reads it |
| `parsed_prototype` | error | A single object where the prototype stands, because it lies outside the instancer; exclude its path and use `InstancedPhysics` for the instances |
| `zero_quaternion` | warning | No rotation |
| `ignored_joint_api` | warning | Limit or drive instance that the joint type does not read |

Authored mass fields are retained without solver-specific mass derivation.
Snapshot identity is prim path plus descriptor kind, not an engine index.

`ArticulationSnapshot(physics, path)` turns a valid articulation into a rooted
forest. Body and joint arrays retain USD units; missing numeric fields are NaN.
There are seven joint DOF slots (distance, translation XYZ, rotation XYZ), with
separate spherical cone limits. The world endpoint is −1, not a rigid body row.
Static colliders and disabled bodies count as the world. Loop joints with
`physics:excludeFromArticulation` are listed but never appear in `parent_joints`.
Mass values are not derived by a solver.

`InstancedPhysics(stage, path, time)` parses the prototypes of a `PointInstancer`
once, in `physics`, and places them per instance. A row is a rigid body, or a
shape without a body, of one active instance: `descriptors()` indexes
`physics.descriptors()`, `instances()` and `ids()` name the instance, and
`transforms`, `positions`, `orientations`, `scales` and the velocities are in world
space. Prototypes that are `over` or `class` prims and physics in nested instancers
raise `unsupported`.

### Vendor attributes

USD files for simulators carry data in schemas that OpenUSD does not know, such as
`physxJoint:`, `physxArticulation:`, `isaac:` or `newton:`. usd-mojo delivers these
values as authored; what they mean is up to the solver that imports them.

```mojo
var joints = find_prims(stage, property="physxJoint:")
var names = property_names(stage, joints, "physxJoint:")
var speed = AttributeColumn(
    stage, joints, "physxJoint:maxJointVelocity", "float"
)
var values = speed.view[DType.float32]()   # NaN where nothing is set
var states = speed.states()                # 0 missing, 1 fallback, 2 authored
```

`find_prims` selects by type, applied schema, authored property or namespace.
Compare `property_names` with the names the importer understands to report the
rest instead of dropping it. A column is strict about its type: a prim that authors
another type raises `type_mismatch` with its path. Array types give rows of
different length, bounded by `offsets()`; the type `rel` gives relationship targets,
such as `isaac:physics:robotJoints`. Sensors work the same way:
`find_prims(stage, type_name="IsaacImuSensor")`, then a column per attribute.

### Writing simulation state

`PoseWriter` and `ColumnWriter` resolve paths once and then write all rows per call:

```mojo
var poses = PoseWriter(stage, bodies)
var angles = ColumnWriter(
    stage, joints, "state:angular:physics:position", "float"
)
for step in range(steps):
    # positions XYZ, orientations WXYZ, in world space and stage units
    poses.write(stage, positions, orientations, TimeCode.at(Float64(step)))
    angles.write(stage, positions_in_degrees, TimeCode.at(Float64(step)))
```

With `TimeCode.at` this records an animation, without a time it updates the live
state. `examples/simulate.mojo` runs such a loop from the parsed scene to a recording
in a separate layer. Edits go to the stage's edit target; a session layer or a separate sublayer
keeps the scene file unchanged. Poses are what `PhysicsSnapshot` reports, so they
can be written back unchanged. `PoseWriter` replaces `xformOpOrder` by its own
operations `xformOp:translate:usd_mojo` and `xformOp:orient:usd_mojo` and keeps the
scale and shear of the first capture as a separate operation. The
earlier operations stay in the file, but their order is only kept if the edit target
is another layer.

The first sample also authors the unchanged default pose, so that the recorded layer
does not move the prims at the default time. USD takes `upAxis`, `metersPerUnit`,
`kilogramsPerUnit` and the time range from the root layer only: copy them when a
recording becomes the root layer above the scene.

Prims inside instances cannot be written. If a stronger layer hides the result, the
first write raises; edits made until then remain. Poses of a `PointInstancer` are
written with `InstancedPhysics.write`, into `positions` and `orientationsf`. It blocks
`velocities`, `accelerations` and `angularVelocities` at that time, because USD would
move the instances by the old velocities instead of towards the next pose. Default
values have no effect at time codes if there are samples.

### Lights and render products

`read_light` resolves any light and computes `emission` from color, intensity,
exposure and color temperature. Files from before OpenUSD 21.02, including many
published simulator assets, author `intensity` instead of `inputs:intensity`. The SDK
ignores these names, so such a light has default values; `ignored_inputs` lists them.

`read_render_product` gives the image size, the outputs and the aperture after the
aspect ratio policy, for the camera that `read_camera` describes. Simulators
author one `RenderProduct` per camera sensor. `read_render_settings` resolves the
products of a `RenderSettings` prim together with the values they inherit from it.
Neither renders an image.

### Catalogs and splines

`value_types()` lists the linked SDK's registered names, roles and array/view
capabilities. `schema_types()` lists registered schemas and their property names.
`schema_definition(name)` describes property kinds, value types, roles, variability,
fallback availability, value support and metadata keys directly from the SDK.
`schema_fallback(schema, property)` reads a registered fallback without creating
a stage or prim. `SchemaBatch(stage, paths, time)` captures ordered composed
prim schemas in one native traversal; `snapshot(index)` owns its data independently.
The generated value dispatch is checked by `tools/generate.py --check`. Opaque
and group markers have no generic component representation. Path expressions
retain SDK text, including relative paths and expression references.

`Spline(type_name="double", curve="bezier")` owns a Ts spline.
`Spline(stage, path, attribute)` captures a resolved spline; `Spline(other)`
makes an independent copy. Knots support held/linear/curve/value-block interpolation,
dual values, tangents and tangent algorithms. Evaluation returns Float64, including
for Float16/32 knot storage. Extrapolation, loop settings and knot metadata are
retained. `author(stage, path, name)` uses the current mapped edit target and USD
unit/time conventions. USDA/USDC output can require a newer crate format for
splines and timecode-valued splines; the SDK chooses that format.

### Geometry and assets

`Stage.world_transforms_into(paths, output, time)` shares an SDK transform cache
across the requested prims. `world_transforms` allocates the same packed output.
`transform_points_into(points, matrix, output)` applies a USD row-vector affine
matrix to packed Float32 XYZ points using native SIMD Float64 arithmetic.

`MeshBatch(stage, root, time)` owns unique mesh geometry, local topology and
world matrices in traversal order. `geometry_indices()` maps instance paths
to geometry sources; offset arrays count elements, not scalar components.
`include_surface_data=True` adds flattened resolved normals and `st` UVs, including
inherited constant primvars. `surface_indices()` maps each instance to its surface
record in the normal/UV offset and interpolation arrays; geometry still shares
prototype topology even when inherited surface values differ.
`include_materials=True` adds the bound materials: `mesh_materials()` holds an index into
`materials()` per instance. A mesh with material subsets also has a record in
`face_records()`, which bounds one index per face in `face_materials()`; without
subsets the record is −1. Instances share a record if their materials are the same. Half and Double vectors narrow to
Float32 with finite/range checks; blocked values are absent. `parallel=True` opts into SDK
read-only mesh extraction. Borrowed spans cannot outlive their owner.
`Stage.bake_mesh(path, level, time)` uses uniform OpenSubdiv refinement (levels
1–6, Catmull-Clark, Loop or bilinear) and produces local-space triangles with
crease, corner and hole tags respected. It does not bake primvars or compute
an exact limit surface or a collision approximation.

`AssetBatch(stage, paths, byte_budget=..., parallel=True)` resolves explicit
paths relative to the root layer within its resolver context, deduplicates raw
buffers and lends byte spans. It does not recursively traverse or decode assets.

### Optional MAX acceleration

The optional `usd_mojo_max` source module (`accelerators/` in the archive,
`share/usd-mojo/accelerators/` in Conda) uses MAX Core with the matching Mojo
compiler. Add that directory to the consumer's import path. `pack_affine32`
explicitly converts a USD affine matrix to twelve Float32 coefficients;
`transform_points_into(ctx, points, coefficients, output)` accepts device
buffers and enqueues the transform without host copies. The core remains
independent of MAX.
`DeviceSceneBuffers(ctx, batch)` and `DeviceArticulationBuffers(ctx, articulation)`
upload the typed arrays to MAX buffers; Float64 world matrices narrow explicitly
to Float32. `update_transforms_from(stage, time)` reuses both host and device
matrix storage and does not recapture meshes. Rebuild after topology changes.

### Validation

`validate_stage` returns owned, sorted findings with identifiers, severity and
sites, plus selected rules, population mask, unloaded payloads and muted layers.
An empty rule list selects available SDK validators and local mesh/mass checks.
The local rules check mesh topology/finite points and MassAPI numeric validity,
retaining zero-derived values and USD's derived-center sentinel. They do not
certify solver behavior or every physical constraint.

`time=None` requests all authored samples; an explicit `TimeCode` narrows the check.
`max_issues` limits returned detail, while total/error counts remain complete.
`is_valid()` concerns those rules on the composed working set; it does not inspect
inactive, masked, unloaded or unselected contents. Validators do not fix/save data.
The SDK can omit an invalid site's raw path; such a site retains an empty path.
Use `examples/validate_scene.mojo` for a failing exit status when errors are found.

## Optional Hydra imaging

`RenderSession.available_aovs()` lists outputs advertised by the renderer.
`configure_aovs(names)` selects outputs for subsequent renders and invalidates
the previous frame. `aov_info(name)` reports extent, channel count and native
component format. Use `read_float_aov_into` for floating-point/normalized-byte
outputs and `read_int_aov_into` for exact Int32 IDs. `decode_id(prim_id, instance_id)`
resolves IDs from the current frame to the prim and instancer paths and instance
index. IDs are renderer-local, not persistent scene identifiers. Render outputs retain the
renderer convention: `depth` is clip-space depth, not a metric distance map;
Storm's `Neye` is an encoded camera-space normal. Unsupported outputs fail
explicitly; no implicit substitute or CPU fallback is performed.
`calibration()` exposes frame view/projection, viewport intrinsics (bottom-left
raster convention) and distance units. `read_metric_depth_into` converts the
qualified Storm depth convention to axial metres, with +inf background and
NaN invalid samples. `read_segmentation(instances=True)` returns per-pixel
labels and a unique prim/instancer/index table using Storm's instanceId AOV.
On Metal, integer AOVs require `HDX_MSAA_SAMPLE_COUNT=1` before process startup
because multisample integer resolves can return incorrect IDs. Multisampled
integer readback is rejected before writing the destination.

`from usd_mojo.imaging import RenderSession, RenderImage, renderer_plugins` uses
an opt-in native library, built with `USD_MOJO_IMAGING=ON`.

`RenderSession(stage, width, height, renderer="")` retains the stage, Hgi and Hydra
engine. `render(camera, time, max_iterations=8, lighting=True)` submits a frame;
`converged` reports the bounded render result. `readback()` creates an independent
`RenderImage`; `read_into(MutSpan[Float32])` copies into exact-sized caller storage
without retaining its pointer. A failed render invalidates readback until the next
successful render. Session size is fixed; viewport fitting preserves vertical
aperture and conforms horizontal framing to the output aspect ratio. Use and
destroy sessions on the main thread; concurrent stage edits or rendering are unsupported.
Call `close()` before removing the graphics context. A misplaced off-thread
destructor defers GPU cleanup until the next main-thread session operation.
Additional camera-space clipping planes follow the selected camera and time.
SDK rendering warnings raise an error, including shader fallback and missing textures.

```mojo
var session = RenderSession(stage, 640, 480)
session.render("/Camera", TimeCode.at(1))
print(session.backend(), session.renderer())
var image = session.readback()
var pixels = image.pixels()
```

`RenderImage(stage, camera, width, height, ...)` remains the one-shot convenience
API. Images own linear Float32 RGBA and lend `ImmSpan` views tied to their lifetime.
Later renders do not mutate earlier images. Readback maps/synchronizes the renderer
buffer and copies/converts its data; borrowing an image adds no further copy.
Channels and row order are retained without display color conversion.
`texture_view(name)` borrows an exposed Hgi GPU texture without mapping it.
The unsafe native handle is backend-specific, checked against frame validity,
and requires the caller's GPU synchronization and resource-lifetime discipline;
it is not a portable MAX DeviceBuffer. The core package does not link Hydra
or a platform GPU backend.
`render_rgbd_batch_into(cameras, rgba, depth, time)` reuses one Storm session,
returns per-camera calibration and convergence, and writes ordered RGBA and
metric depth into exact-sized caller storage. Rendering is sequential on the
main thread; if a later camera fails, earlier slices may already be written.
Linux applications must supply a current OpenGL 4.5+ context. For local tests,
`USD_MOJO_TEST_GL_CONTEXT=1` builds and preloads the registered SDK shared context.
The helper is not installed or required by the core library.
On the qualified WSLg/Mesa 25 stack, `GALLIUM_DRIVER=d3d12` selects hardware
rendering. The embedding application supplies a registered shared SDK context;
the exact setup is in [Linux evidence](https://github.com/henlamp/usd-mojo/blob/main/docs/evidence/020-linux.json).

Run `pixi run python tools/imaging_check.py` for the one-shot path and
`pixi run python tools/render_session_check.py` for sequences and buffer reuse. To build
an archive with the renderer, run `pixi run python tools/package.py --imaging` and
compile its consumer with `usd-mojo-build --imaging`. Plugin availability depends on
the installed SDK; platform results apply to the recorded driver and SDK setup.

See [compatibility](COMPATIBILITY.md) for error categories,
versioning and acceptance requirements.

## Optional MaterialX

`usd_mojo.materialx` is optional. `MaterialXDocument(filename, library_path)` uses
the native MaterialX SDK for XML, standard/custom libraries, validation, typed
input edits and saving. `shader(element, target="msl")` generates MSL; use
`target="glsl"` for GLSL. Shaders own their sources independently of the document.
Texture-space Metal readbacks own Float32 pixels and lend lifetime-bound spans. These are value-output renders;
surface materials are evaluated by the separate MaterialX-enabled Hydra path.
Hydra surface shading is qualified on Metal and NVIDIA/WSLg; see the
[MaterialX evidence](https://github.com/henlamp/usd-mojo/blob/main/docs/evidence/020-materialx.json) for SDK configuration and cases.
The MaterialX platform helper uses a hidden window; rendering requires the main
thread. File access and XML version upgrades follow MaterialX, without an asset
sandbox. The original file changes only when explicitly saved.

Use `python tools/bootstrap_optional.py` inside Pixi to build the checksum-pinned
MaterialX SDK; `--openusd` additionally builds OpenUSD with MaterialX enabled.
Set `USD_MOJO_MATERIALX_PREFIX` for MaterialX archives and `USD_MOJO_SDK_PREFIX`
when selecting that separate OpenUSD build. The core Conda package remains linked
to its pinned external SDK, without an imaging or MaterialX renderer dependency.

## Native mesh snapshots

`Stage.mesh_snapshot(path, time)` or `MeshSnapshot(stage, path, time)` captures
validated Float32 xyz points and Int32 polygon topology. It owns SDK array
references independently of the stage; subsequent stage edits do not change
the captured arrays. It is move-only and is not shared concurrently.

`points()`, `face_vertex_counts()` and `face_vertex_indices()` return immutable,
contiguous `ImmSpan` values with compiler-tracked snapshot origins. They do not
allocate or copy element storage. Empty meshes retain zero-length views.
Closing or moving the owner while using its old views is rejected by the compiler.

`materialize()` returns independent mutable `MeshData`. `copy_into(points,
counts, indices)` writes to exact-sized `MutSpan` buffers. Length, address extent,
destination overlap and overlap with snapshot storage are checked before writes,
including for foreign pointers. As with any unsafe span construction, the caller
must provide valid memory for its declared element type and extent.

Mesh points remain in local coordinates and stage units; these APIs do not change
precision, evaluate subdivision or transfer storage to a GPU. Stage opening,
snapshot validation and SDK array ownership still use OpenUSD. Native Mojo views
and caller buffers avoid the extra owned-output copy where a consumer permits it.

## File access

Local USDC roots receive bounded bootstrap/section-directory checks before SDK
opening. This avoids malformed directory counts reaching SDK allocation. It
does not validate compressed payloads, referenced files or virtual resolver
assets, and it is not a sandbox or a complete untrusted-file validator.

## Combining libraries

The archive compiler accepts repeated `-I DIRECTORY` arguments for precompiled
dependencies built with the same compiler. Pixi packages in `lib/mojo` are found
automatically. `examples/tensor_cache.mojo` combines USD mesh views, Axisweave
coordinate layouts and FileLock atomic writes; `check-integration` compares its
output with independently authored SDK geometry.
