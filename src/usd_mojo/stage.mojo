# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Move-only scenes and independent, owned geometry snapshots.

The SDK resolves composition. Owned values and mesh snapshots retain their storage;
read-only mesh views borrow an explicit snapshot owner.
One stage must not be accessed concurrently. Matrix storage and units retain
USD conventions, allowing applications to choose their own conversions.
"""
from .errors import UsdError, UsdErrorKind
from ._bridge import (
    _c_bytes,
    _error,
    _check,
    _take_text,
    _take_value,
    _take_strings,
    _make_value,
    _StringsOwner,
    _nonempty_lines,
)
from std.collections import Array, ImmSpan, MutSpan
from std.memory import Pointer
from std.ffi import c_int, external_call
from std.math import isfinite
from .values import Vector3, Quaternion, TransformData
from .value import Value
from .information import AssetPathData, StageInfo, PrimInfo, PrimvarInfo
from .resolver import ResolverContext


@fieldwise_init
struct TimeCode(ImplicitlyCopyable):
    """USD time-code units; default values differ from numeric frame zero."""

    var value: Float64
    var is_default: Bool
    comptime default = Self(0.0, True)

    @staticmethod
    def at(value: Float64) raises UsdError -> Self:
        """Numeric time code; NaN and infinity are rejected."""
        if not isfinite(value):
            raise UsdError(.invalid_argument, "USD time code must be finite")
        return Self(value, False)


@fieldwise_init
struct MeshData(Copyable):
    """Owned local-space xyz Float32 points and Int32 polygon topology.

    Points remain in the stage's units. Winding, orientation, subdivision,
    normals, UVs and materials are separate USD properties; this type does
    not claim to contain a fully prepared render or collision mesh.
    """

    var points: List[Float32]
    var face_vertex_counts: List[Int32]
    var face_vertex_indices: List[Int32]

    def point_count(self) -> Int:
        """Number of points, not of components."""
        return len(self.points) // 3

    def face_count(self) -> Int:
        """Number of polygons."""
        return len(self.face_vertex_counts)


def _validate_time(time: TimeCode) raises UsdError:
    if not time.is_default and not isfinite(time.value):
        raise UsdError(.invalid_argument, "USD time code must be finite")


def sdk_version() -> Int:
    """Return the linked SDK's numeric version, e.g. 2608 for 26.08."""
    return Int(external_call["usdm_sdk_version", c_int]())


struct Stage(Movable):
    """Own an OpenUSD stage. Open existing files, or use create=True.

    File paths resolve on the host. Construction opens the stage with the
    SDK's default load policy. Destruction releases it; save() is explicit.
    Operations author into the current edit target; edit_root() restores root.
    """

    var _handle: UInt64

    def __init__(
        out self,
        var filename: String,
        *,
        create: Bool = False,
        load_payloads: Bool = True,
    ) raises UsdError:
        self._handle = 0
        var _filename_utf8 = _c_bytes(filename)
        if external_call["usdm_abi_version", c_int]() != 4:
            raise UsdError(.incompatible, "Incompatible usd-mojo bridge ABI")
        if create or load_payloads:
            self._handle = external_call["usdm_stage_open", UInt64](
                _filename_utf8.unsafe_ptr(), c_int(create)
            )
        else:
            self._handle = external_call["usdm_stage_open_policy", UInt64](
                _filename_utf8.unsafe_ptr(), c_int(0)
            )
        if not self._handle:
            raise _error()

    def __init__(
        out self,
        var filename: String,
        population_mask: List[String],
        *,
        load_payloads: Bool = True,
        search_paths: List[String] = List[String](),
    ) raises UsdError:
        """Open directly with a population mask, before composing excluded prims.

        An empty mask opens an empty working set; ["/"] includes the full stage.
        Search paths configure the SDK default asset resolver for this stage.
        """
        self._handle = 0
        if external_call["usdm_abi_version", c_int]() != 4:
            raise UsdError(.incompatible, "Incompatible usd-mojo bridge ABI")
        var path = _c_bytes(filename)
        var mask = _StringsOwner(population_mask)
        var search = _StringsOwner(search_paths)
        self._handle = external_call["usdm_stage_open_masked", UInt64](
            path.unsafe_ptr(), mask.handle, search.handle, c_int(load_payloads)
        )
        if not self._handle:
            raise _error()

    def __init__(
        out self,
        filename: String,
        context: ResolverContext,
        *,
        population_mask: List[String] = [String("/")],
        load_payloads: Bool = True,
    ) raises UsdError:
        self._handle = 0
        if external_call["usdm_abi_version", c_int]() != 4:
            raise UsdError(.incompatible, "OpenUSD bridge ABI mismatch")
        var f = _c_bytes(filename)
        var mask = _StringsOwner(population_mask)
        self._handle = external_call["usdm_stage_open_context", UInt64](
            f.unsafe_ptr(), context._handle, mask.handle, c_int(load_payloads)
        )
        if not self._handle:
            raise _error()

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_stage_close", NoneType](self._handle)

    def _text(
        self,
        kind: Int,
        var path: String = "",
        var name: String = "",
        time: TimeCode = .default,
    ) raises UsdError -> String:
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        _validate_time(time)
        var handle = external_call["usdm_text_snapshot", UInt64](
            self._handle,
            _path_utf8.unsafe_ptr(),
            c_int(kind),
            _name_utf8.unsafe_ptr(),
            time.value,
            c_int(time.is_default),
        )
        return _take_text(handle)

    def read_value(
        self, var path: String, var name: String, time: TimeCode = .default
    ) raises UsdError -> Value:
        """Read a composed attribute of any type that `Value` supports."""
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        _validate_time(time)
        var handle = external_call["usdm_value_read", UInt64](
            self._handle,
            _path_utf8.unsafe_ptr(),
            _name_utf8.unsafe_ptr(),
            time.value,
            c_int(time.is_default),
        )
        return _take_value(handle)

    def set_value(
        mut self,
        var path: String,
        var name: String,
        value: Value,
        time: TimeCode = .default,
    ) raises UsdError:
        """Author a scalar/array without silently changing its USD type.

        Exact signed/unsigned 64-bit integers never pass through Float64.
        Shape, storage channel and narrowing ranges are checked before authoring.
        """
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        _validate_time(time)
        var owner = _make_value(value)
        _check(
            Int64(
                external_call["usdm_value_write", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _name_utf8.unsafe_ptr(),
                    time.value,
                    c_int(time.is_default),
                    owner.handle,
                )
            )
        )

    def add_reference(
        mut self,
        var path: String,
        var asset_path: String,
        var prim_path: String = "",
        offset: Float64 = 0,
        scale: Float64 = 1,
    ) raises UsdError:
        """Add an external or internal reference at the current edit target."""
        var _path_utf8 = _c_bytes(path)
        var _asset_path_utf8 = _c_bytes(asset_path)
        var _prim_path_utf8 = _c_bytes(prim_path)
        _check(
            Int64(
                external_call["usdm_add_reference", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _asset_path_utf8.unsafe_ptr(),
                    _prim_path_utf8.unsafe_ptr(),
                    offset,
                    scale,
                )
            )
        )

    def add_sublayer(
        mut self,
        var asset_path: String,
        offset: Float64 = 0,
        scale: Float64 = 1,
    ) raises UsdError:
        """Add the weakest sublayer to the current edit target's layer."""
        var _asset_path_utf8 = _c_bytes(asset_path)
        _check(
            Int64(
                external_call["usdm_add_sublayer", c_int](
                    self._handle,
                    _asset_path_utf8.unsafe_ptr(),
                    offset,
                    scale,
                )
            )
        )

    def set_default_prim(mut self, var path: String) raises UsdError:
        """Author the root prim that references without a prim path target."""
        var _path_utf8 = _c_bytes(path)
        _check(
            Int64(
                external_call["usdm_default_prim", c_int](
                    self._handle, _path_utf8.unsafe_ptr()
                )
            )
        )

    def select_variant(
        mut self,
        var path: String,
        var set_name: String,
        var choice: String,
        create: Bool = False,
    ) raises UsdError:
        """Author a variant selection; `create=True` adds a missing set or
        variant.
        """
        var _path_utf8 = _c_bytes(path)
        var _set_name_utf8 = _c_bytes(set_name)
        var _choice_utf8 = _c_bytes(choice)
        _check(
            Int64(
                external_call["usdm_variant", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _set_name_utf8.unsafe_ptr(),
                    _choice_utf8.unsafe_ptr(),
                    c_int(create),
                )
            )
        )

    def edit_variant(
        mut self, var path: String, var set_name: String
    ) raises UsdError:
        """Author into the selected variant until edit_root() is called."""
        var _path_utf8 = _c_bytes(path)
        var _set_name_utf8 = _c_bytes(set_name)
        _check(
            Int64(
                external_call["usdm_variant_edit", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _set_name_utf8.unsafe_ptr(),
                )
            )
        )

    def edit_root(mut self) raises UsdError:
        """Direct further edits to the root layer again."""
        _check(Int64(external_call["usdm_root_edit", c_int](self._handle)))

    def add_relationship_target(
        mut self, var path: String, var name: String, var target: String
    ) raises UsdError:
        """Add one target, creating the relationship if needed."""
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        var _target_utf8 = _c_bytes(target)
        _check(
            Int64(
                external_call["usdm_relationship", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _name_utf8.unsafe_ptr(),
                    _target_utf8.unsafe_ptr(),
                    c_int(0),
                )
            )
        )

    def clear_relationship_targets(
        mut self, var path: String, var name: String
    ) raises UsdError:
        """Author an empty target list, which hides weaker targets."""
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        var empty = String("")
        var _empty_utf8 = _c_bytes(empty)
        _check(
            Int64(
                external_call["usdm_relationship", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _name_utf8.unsafe_ptr(),
                    _empty_utf8.unsafe_ptr(),
                    c_int(1),
                )
            )
        )

    def default_prim(self) raises UsdError -> String:
        """Path of the default prim, or an empty string."""
        return self._text(12)

    def material_path(
        self, var path: String, var purpose: String = ""
    ) raises UsdError -> String:
        """Resolve inherited SDK material bindings for all/preview/full purpose.
        """
        return self._text(10, path, purpose)

    def interpolation(
        self, var path: String, var name: String
    ) raises UsdError -> String:
        """Read authored interpolation metadata; an empty string means absent.
        """
        return self._text(11, path, name)

    def _apply_schema(
        mut self,
        var path: String,
        var schema: String,
        var instance: String,
        allow_unregistered: Bool,
    ) raises UsdError:
        var _path_utf8 = _c_bytes(path)
        var _schema_utf8 = _c_bytes(schema)
        var _instance_utf8 = _c_bytes(instance)
        _check(
            Int64(
                external_call["usdm_apply_schema", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _schema_utf8.unsafe_ptr(),
                    _instance_utf8.unsafe_ptr(),
                    c_int(allow_unregistered),
                )
            )
        )

    def apply_schema(
        mut self,
        var path: String,
        var schema: String,
        var instance: String = "",
    ) raises UsdError:
        """Apply a registered single/multiple-apply API schema after SDK validation.

        A name without a registered schema raises `not_found`.
        """
        self._apply_schema(path^, schema^, instance^, False)

    def apply_schema(
        mut self,
        var path: String,
        var schema: String,
        var instance: String = "",
        *,
        allow_unregistered: Bool,
    ) raises UsdError:
        """Apply an API schema that may be unknown to the SDK.

        With `allow_unregistered` an unknown name is authored as given, for
        example `PhysxRigidBodyAPI` without its plugin. It defines no properties
        and gets no validation, so that a misspelling stays unnoticed.
        Registered schemas are always validated.
        """
        self._apply_schema(path^, schema^, instance^, allow_unregistered)

    def _information(
        self,
        kind: Int,
        path: String = "",
        name: String = "",
        key: String = "",
        dictionary: String = "",
    ) raises UsdError -> List[String]:
        var p = _c_bytes(path)
        var n = _c_bytes(name)
        var k = _c_bytes(key)
        var d = _c_bytes(dictionary)
        return _take_strings(
            external_call["usdm_information", UInt64](
                self._handle,
                c_int(kind),
                p.unsafe_ptr(),
                n.unsafe_ptr(),
                k.unsafe_ptr(),
                d.unsafe_ptr(),
            )
        )

    def stage_info(self) raises UsdError -> StageInfo:
        """Composed time range and rates."""
        var v = List[Float64](length=5, fill=0)
        _check(
            Int64(
                external_call["usdm_stage_info", c_int](
                    self._handle, v.unsafe_ptr(), Int64(5)
                )
            )
        )
        return StageInfo(v[0], v[1], v[2], v[3], Bool(v[4]))

    def set_time_range(
        mut self,
        start: Float64,
        end: Float64,
        time_codes_per_second: Float64 = 24,
        frames_per_second: Float64 = 24,
    ) raises UsdError:
        """Author the time range and rates on the stage."""
        _check(
            Int64(
                external_call["usdm_time_range", c_int](
                    self._handle,
                    start,
                    end,
                    time_codes_per_second,
                    frames_per_second,
                )
            )
        )

    def prim_info(self, path: String) raises UsdError -> PrimInfo:
        """Type, activation, payload and instancing state of a prim."""
        var p = _c_bytes(path)
        var f = List[Int32](length=7, fill=0)
        _check(
            Int64(
                external_call["usdm_prim_flags", c_int](
                    self._handle, p.unsafe_ptr(), f.unsafe_ptr(), Int64(7)
                )
            )
        )
        var prototype = self._information(7, path)
        return PrimInfo(
            self.prim_type(path),
            Bool(f[0]),
            Bool(f[1]),
            Bool(f[2]),
            Bool(f[3]),
            Bool(f[4]),
            Bool(f[5]),
            Bool(f[6]),
            prototype[0],
        )

    def prototype_paths(self) raises UsdError -> List[String]:
        """Prototype paths, which are valid only until the stage recomposes."""
        return self._information(2)

    def instance_paths(self) raises UsdError -> List[String]:
        """Default prim traversal with instance proxies expanded by the SDK."""
        return self._information(13)

    def all_prim_paths(self) raises UsdError -> List[String]:
        """SDK TraverseAll: includes inactive/undefined/abstract prims."""
        return self._information(14)

    def layer_identifiers(self) raises UsdError -> List[String]:
        """Session, root and sublayers from strongest to weakest.

        Layers behind references and payloads are not included; use
        `dependencies`.
        """
        return self._information(3)

    def loadable_paths(self) raises UsdError -> List[String]:
        """Prims with payloads, loaded or not."""
        return self._information(0)

    def loaded_paths(self) raises UsdError -> List[String]:
        """Prims whose payload is loaded."""
        return self._information(1)

    def set_payload_loaded(
        mut self, path: String, loaded: Bool
    ) raises UsdError:
        """Load a prim's payload with its descendants, or unload it."""
        var p = _c_bytes(path)
        _check(
            Int64(
                external_call["usdm_payload", c_int](
                    self._handle, p.unsafe_ptr(), c_int(loaded)
                )
            )
        )

    def add_payload(
        mut self, path: String, asset: String, prim_path: String = ""
    ) raises UsdError:
        """Add a payload; an empty `prim_path` selects the default prim."""
        var p = _c_bytes(path)
        var a = _c_bytes(asset)
        var t = _c_bytes(prim_path)
        _check(
            Int64(
                external_call["usdm_add_payload", c_int](
                    self._handle, p.unsafe_ptr(), a.unsafe_ptr(), t.unsafe_ptr()
                )
            )
        )

    def set_instanceable(mut self, path: String, enabled: Bool) raises UsdError:
        """Allow the SDK to share the composition of equal prims."""
        var p = _c_bytes(path)
        _check(
            Int64(
                external_call["usdm_set_instanceable", c_int](
                    self._handle, p.unsafe_ptr(), c_int(enabled)
                )
            )
        )

    def variant_sets(self, path: String) raises UsdError -> List[String]:
        """Names of the composed variant sets."""
        return self._information(4, path)

    def variant_names(
        self, path: String, set_name: String
    ) raises UsdError -> List[String]:
        """Names of the variants in one set."""
        return self._information(5, path, set_name)

    def variant_selection(
        self, path: String, set_name: String
    ) raises UsdError -> String:
        """Composed selection, or an empty string."""
        var value = self._information(6, path, set_name)
        return value[0]

    def composition_errors(self) raises UsdError -> List[String]:
        """SDK composition diagnostics, including unresolved composition arcs.
        """
        return self._information(12)

    def connections(
        self, path: String, name: String
    ) raises UsdError -> List[String]:
        """Composed connection sources of an attribute."""
        return self._information(11, path, name)

    def attribute_type(
        self, path: String, name: String
    ) raises UsdError -> String:
        """USD type name of an attribute, for example `float3[]`."""
        var result = self._information(8, path, name)
        return result[0]

    def time_samples(
        self, path: String, name: String
    ) raises UsdError -> List[Float64]:
        """Authored sample times; empty for a constant value."""
        var p = _c_bytes(path)
        var n = _c_bytes(name)
        var handle = external_call["usdm_time_samples", UInt64](
            self._handle, p.unsafe_ptr(), n.unsafe_ptr()
        )
        if not handle:
            raise _error()
        var owner = _ArrayOwner(handle)
        var count = external_call["usdm_array_size", Int64](owner.handle)
        _check(count)
        var values = List[Float64](length=Int(count), fill=0)
        _check(
            Int64(
                external_call["usdm_array_copy", c_int](
                    owner.handle, values.unsafe_ptr(), count
                )
            )
        )
        return values^

    def asset_path(
        self,
        path: String,
        name: String,
        time: TimeCode = .default,
        index: Int = 0,
    ) raises UsdError -> AssetPathData:
        """Read an asset path attribute; `index` selects an array element."""
        _validate_time(time)
        var p = _c_bytes(path)
        var n = _c_bytes(name)
        var v = _take_strings(
            external_call["usdm_asset_paths", UInt64](
                self._handle,
                p.unsafe_ptr(),
                n.unsafe_ptr(),
                time.value,
                c_int(time.is_default),
                Int64(index),
            )
        )
        return AssetPathData(v[0], v[1], v[2])

    def primvar_info(
        self, path: String, name: String
    ) raises UsdError -> PrimvarInfo:
        """Read how a primvar maps to geometry; `name` includes `primvars:`."""
        var p = _c_bytes(path)
        var n = _c_bytes(name)
        var v = List[Int64](length=2, fill=0)
        _check(
            Int64(
                external_call["usdm_primvar_info", c_int](
                    self._handle,
                    p.unsafe_ptr(),
                    n.unsafe_ptr(),
                    v.unsafe_ptr(),
                    Int64(2),
                )
            )
        )
        var interpolation = _take_text(
            external_call["usdm_primvar_interpolation", UInt64](
                self._handle, p.unsafe_ptr(), n.unsafe_ptr(), c_int(0)
            )
        )
        return PrimvarInfo(interpolation^, Int(v[0]), Int(v[1]))

    def normals_interpolation(self, path: String) raises UsdError -> String:
        """Interpolation of a mesh's `normals` attribute."""
        var p = _c_bytes(path)
        var n = _c_bytes("")
        return _take_text(
            external_call["usdm_primvar_interpolation", UInt64](
                self._handle, p.unsafe_ptr(), n.unsafe_ptr(), c_int(1)
            )
        )

    def metadata_names(
        self, path: String = "", attribute: String = ""
    ) raises UsdError -> List[String]:
        """Empty path selects stage metadata; empty attribute selects prim metadata.
        """
        return self._information(9, path, attribute)

    def metadata_dictionary_keys(
        self,
        key: String,
        path: String = "",
        attribute: String = "",
        dictionary: String = "",
    ) raises UsdError -> List[String]:
        """Keys of dictionary metadata; `dictionary` selects a nested one."""
        return self._information(10, path, attribute, key, dictionary)

    def read_metadata(
        self,
        key: String,
        path: String = "",
        attribute: String = "",
        dictionary: String = "",
    ) raises UsdError -> Value:
        """Read a supported typed metadata leaf; dictionaries use explicit keys.
        """
        var p = _c_bytes(path)
        var a = _c_bytes(attribute)
        var k = _c_bytes(key)
        var d = _c_bytes(dictionary)
        return _take_value(
            external_call["usdm_metadata_read", UInt64](
                self._handle,
                p.unsafe_ptr(),
                a.unsafe_ptr(),
                k.unsafe_ptr(),
                d.unsafe_ptr(),
            )
        )

    def prim_paths(self) raises UsdError -> List[String]:
        """Active, defined, loaded, non-abstract prims; instances unexpanded."""
        return _nonempty_lines(self._text(0))

    def prim_type(self, var path: String) raises UsdError -> String:
        """Schema type name, or an empty string for an untyped prim."""
        return self._text(1, path)

    def applied_schemas(self, var path: String) raises UsdError -> List[String]:
        """Applied API schemas, including authored names without a registered
        schema, such as those of an engine plugin that is not installed.

        Registered schemas come first in SDK order; the others follow in their
        composed `apiSchemas` order.
        """
        return _nonempty_lines(self._text(5, path))

    def has_schema(
        self, var path: String, name: String
    ) raises UsdError -> Bool:
        """Whether this API schema is applied to the prim itself.

        Multiple-apply schemas need their instance, as in
        `PhysicsDriveAPI:angular`.
        """
        var schemas = self.applied_schemas(path)
        for schema in schemas:
            if schema == name:
                return True
        return False

    def relationship_names(
        self, var path: String
    ) raises UsdError -> List[String]:
        """All relationship names of a prim."""
        return _nonempty_lines(self._text(6, path))

    def relationship_targets(
        self, var path: String, var name: String
    ) raises UsdError -> List[String]:
        """Composed and forwarded targets, owning their path strings."""
        return _nonempty_lines(self._text(7, path, name))

    def physics_material_path(self, var path: String) raises UsdError -> String:
        """Resolve inherited physics-purpose material binding through the SDK.
        """
        return self._text(8, path)

    def closest_schema(
        self, var path: String, var schema: String
    ) raises UsdError -> String:
        """Nearest ancestor (including self) carrying the applied API schema."""
        return self._text(9, path, schema)

    def is_instance(self, var path: String) raises UsdError -> Bool:
        """Whether the prim is an instance that shares a prototype."""
        var _path_utf8 = _c_bytes(path)
        var status = external_call["usdm_prim_instance", c_int](
            self._handle, _path_utf8.unsafe_ptr()
        )
        _check(Int64(status))
        return Bool(status)

    def has_attribute(
        self, var path: String, var name: String
    ) raises UsdError -> Bool:
        """Whether the attribute exists, also without a value."""
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        var status = external_call["usdm_attr_state", c_int](
            self._handle,
            _path_utf8.unsafe_ptr(),
            _name_utf8.unsafe_ptr(),
            c_int(0),
        )
        _check(Int64(status))
        return Bool(status)

    def has_authored_value(
        self, var path: String, var name: String
    ) raises UsdError -> Bool:
        """Whether a layer authors a value; schema fallbacks return False."""
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        var status = external_call["usdm_attr_state", c_int](
            self._handle,
            _path_utf8.unsafe_ptr(),
            _name_utf8.unsafe_ptr(),
            c_int(1),
        )
        _check(Int64(status))
        return Bool(status)

    def kilograms_per_unit(self) raises UsdError -> Float64:
        """Mass unit in kilograms; 1 if unauthored."""
        var value = List[Float64](length=1, fill=0)
        _check(
            Int64(
                external_call["usdm_kilograms_per_unit", c_int](
                    self._handle, value.unsafe_ptr()
                )
            )
        )
        return value[0]

    def _components(
        self,
        var path: String,
        var name: String,
        kind: Int,
        count: Int,
        time: TimeCode,
    ) raises UsdError -> List[Float64]:
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        _validate_time(time)
        var values = List[Float64](length=count, fill=0)
        _check(
            Int64(
                external_call["usdm_components", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _name_utf8.unsafe_ptr(),
                    time.value,
                    c_int(time.is_default),
                    c_int(kind),
                    values.unsafe_ptr(),
                    Int64(count),
                )
            )
        )
        return values^

    def read_vector3(
        self, var path: String, var name: String, time: TimeCode = .default
    ) raises UsdError -> Vector3:
        """Read a float or double vector with three components."""
        var v = self._components(path, name, 0, 3, time)
        return Vector3(v[0], v[1], v[2])

    def read_quaternion(
        self, var path: String, var name: String, time: TimeCode = .default
    ) raises UsdError -> Quaternion:
        """Read a float or double quaternion."""
        var q = self._components(path, name, 1, 4, time)
        return Quaternion(q[0], q[1], q[2], q[3])

    def read_matrix4(
        self, var path: String, var name: String, time: TimeCode = .default
    ) raises UsdError -> List[Float64]:
        """Read a `matrix4d` as 16 row-major values."""
        return self._components(path, name, 2, 16, time)

    def transform(
        self, var path: String, time: TimeCode = .default
    ) raises UsdError -> TransformData:
        """World position, rotation and scale.

        Shear, reflection and zero scale raise; use `world_transform` for those.
        """
        var _path_utf8 = _c_bytes(path)
        _validate_time(time)
        var v = List[Float64](length=10, fill=0)
        _check(
            Int64(
                external_call["usdm_transform", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    time.value,
                    c_int(time.is_default),
                    v.unsafe_ptr(),
                    Int64(10),
                )
            )
        )
        return TransformData(
            Vector3(v[0], v[1], v[2]),
            Quaternion(v[3], v[4], v[5], v[6]),
            Vector3(v[7], v[8], v[9]),
        )

    def _numeric_array(
        self, var path: String, var name: String, kind: Int, time: TimeCode
    ) raises UsdError -> List[Float64]:
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        _validate_time(time)
        var handle = external_call["usdm_array_snapshot", UInt64](
            self._handle,
            _path_utf8.unsafe_ptr(),
            _name_utf8.unsafe_ptr(),
            time.value,
            c_int(time.is_default),
            c_int(kind),
        )
        if not handle:
            raise _error()
        var owner = _ArrayOwner(handle)
        var count = external_call["usdm_array_size", Int64](owner.handle)
        _check(count)
        var values = List[Float64](length=Int(count), fill=0)
        _check(
            Int64(
                external_call["usdm_array_copy", c_int](
                    owner.handle, values.unsafe_ptr(), count
                )
            )
        )
        return values^

    def read_float_array(
        self, var path: String, var name: String, time: TimeCode = .default
    ) raises UsdError -> List[Float64]:
        """Read a float or double array."""
        return self._numeric_array(path, name, 0, time)

    def _primvar_indexed(
        self, path: String, name: String
    ) raises UsdError -> Bool:
        """Whether a primvar has indices; blocked ones do not count."""
        var p = _c_bytes(path)
        var n = _c_bytes(name)
        var indexed = external_call["usdm_primvar_indexed", c_int](
            self._handle, p.unsafe_ptr(), n.unsafe_ptr()
        )
        _check(Int64(indexed))
        return indexed != 0

    def read_int_array(
        self, var path: String, var name: String, time: TimeCode = .default
    ) raises UsdError -> List[Int32]:
        """Read an `int[]` array."""
        var values = self._numeric_array(path, name, 1, time)
        var result = List[Int32](capacity=len(values))
        for value in values:
            result.append(Int32(value))
        return result^

    def read_vector3_array(
        self, var path: String, var name: String, time: TimeCode = .default
    ) raises UsdError -> List[Vector3]:
        """Read an array of float or double vectors with three components."""
        var values = self._numeric_array(path, name, 2, time)
        var result = List[Vector3](capacity=len(values) // 3)
        for i in range(len(values) // 3):
            result.append(
                Vector3(values[3 * i], values[3 * i + 1], values[3 * i + 2])
            )
        return result^

    def attribute_names(self, var path: String) raises UsdError -> List[String]:
        """Composed attributes including schema fallback properties."""
        return _nonempty_lines(self._text(2, path))

    def read_text(
        self, var path: String, var name: String, time: TimeCode = .default
    ) raises UsdError -> String:
        """Read a string or token value; unsupported types raise an error."""
        return self._text(3, path, name, time)

    def up_axis(self) raises UsdError -> String:
        """Up axis `Y` or `Z` of the root or session layer; sublayers do not count.
        """
        return self._text(4)

    def meters_per_unit(self) raises UsdError -> Float64:
        """Length unit in meters; 0.01 if the root and session layer have none."""
        var value = List[Float64](length=1, fill=0)
        _check(
            Int64(
                external_call["usdm_meters_per_unit", c_int](
                    self._handle, value.unsafe_ptr()
                )
            )
        )
        return value[0]

    def read_float(
        self, var path: String, var name: String, time: TimeCode = .default
    ) raises UsdError -> Float64:
        """Read a float or double attribute, retaining Float64 precision."""
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        _validate_time(time)
        var value = List[Float64](length=1, fill=0)
        _check(
            Int64(
                external_call["usdm_read_float", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _name_utf8.unsafe_ptr(),
                    time.value,
                    c_int(time.is_default),
                    value.unsafe_ptr(),
                )
            )
        )
        return value[0]

    def time_codes_per_second(self) raises UsdError -> Float64:
        """Composed stage rate for converting seconds to numeric time codes."""
        var value = List[Float64](length=1, fill=0)
        _check(
            Int64(
                external_call["usdm_time_codes_per_second", c_int](
                    self._handle, value.unsafe_ptr()
                )
            )
        )
        return value[0]

    def read_bool(
        self, var path: String, var name: String, time: TimeCode = .default
    ) raises UsdError -> Bool:
        """Read a `bool` attribute."""
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        _validate_time(time)
        var value = List[c_int](length=1, fill=0)
        _check(
            Int64(
                external_call["usdm_read_bool", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _name_utf8.unsafe_ptr(),
                    time.value,
                    c_int(time.is_default),
                    value.unsafe_ptr(),
                )
            )
        )
        return Bool(value[0])

    def set_float(
        mut self,
        var path: String,
        var name: String,
        value: Float64,
        time: TimeCode = .default,
    ) raises UsdError:
        """Author a float/double; create a custom double if missing.

        Infinity is valid, for example for an open joint limit; NaN is not.
        """
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        _validate_time(time)
        _check(
            Int64(
                external_call["usdm_set_float", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _name_utf8.unsafe_ptr(),
                    time.value,
                    c_int(time.is_default),
                    value,
                )
            )
        )

    def set_bool(
        mut self,
        var path: String,
        var name: String,
        value: Bool,
        time: TimeCode = .default,
    ) raises UsdError:
        """Author a bool; create a custom attribute if missing."""
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        _validate_time(time)
        _check(
            Int64(
                external_call["usdm_set_bool", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _name_utf8.unsafe_ptr(),
                    time.value,
                    c_int(time.is_default),
                    c_int(value),
                )
            )
        )

    def set_text(
        mut self,
        var path: String,
        var name: String,
        var value: String,
        time: TimeCode = .default,
    ) raises UsdError:
        """Author a string or token; create a custom string if missing."""
        var _path_utf8 = _c_bytes(path)
        var _name_utf8 = _c_bytes(name)
        var _value_utf8 = _c_bytes(value)
        _validate_time(time)
        _check(
            Int64(
                external_call["usdm_set_text", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _name_utf8.unsafe_ptr(),
                    time.value,
                    c_int(time.is_default),
                    _value_utf8.unsafe_ptr(),
                )
            )
        )

    def define_prim(
        mut self, var path: String, var type_name: String = ""
    ) raises UsdError:
        """Define ancestors as needed and assign the supplied schema type."""
        var _path_utf8 = _c_bytes(path)
        var _type_name_utf8 = _c_bytes(type_name)
        _check(
            Int64(
                external_call["usdm_define_prim", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    _type_name_utf8.unsafe_ptr(),
                )
            )
        )

    def save(mut self) raises UsdError:
        """Save the root layer with its composition arcs and overrides."""
        _check(Int64(external_call["usdm_stage_save", c_int](self._handle)))

    def export(self, var filename: String) raises UsdError:
        """Flatten the working set; reject unregistered metadata that SDK would drop.

        Use Layer.export to preserve layer structure and unknown vendor fields.
        """
        var _filename_utf8 = _c_bytes(filename)
        _check(
            Int64(
                external_call["usdm_stage_export", c_int](
                    self._handle, _filename_utf8.unsafe_ptr()
                )
            )
        )

    def world_transform(
        self, var path: String, time: TimeCode = .default
    ) raises UsdError -> List[Float64]:
        """16 row-major values of USD's row-vector local-to-world matrix.

        Translation is in elements 12, 13, 14; values retain stage units.
        Numeric time codes are frames, not seconds.
        """
        var _path_utf8 = _c_bytes(path)
        _validate_time(time)
        var values = List[Float64](length=16, fill=0)
        _check(
            Int64(
                external_call["usdm_world_transform", c_int](
                    self._handle,
                    _path_utf8.unsafe_ptr(),
                    time.value,
                    c_int(time.is_default),
                    values.unsafe_ptr(),
                    Int64(16),
                )
            )
        )
        return values^

    def mesh_snapshot(
        self, path: String, time: TimeCode = .default
    ) raises UsdError -> MeshSnapshot:
        """Own a validated snapshot whose views borrow the snapshot, not the stage.
        """
        return MeshSnapshot(self, path, time)

    def bake_mesh(
        self, path: String, level: Int, time: TimeCode = .default
    ) raises UsdError -> MeshSnapshot:
        """Bake uniform OpenSubdiv geometry to local-space triangles.

        Levels 1..6; Catmull-Clark, Loop and bilinear. Does not bake primvars.
        """
        if level < 1 or level > 6:
            raise UsdError(.invalid_argument, "Subdivision level must be 1..6")
        return MeshSnapshot(self, path, time, subdivision_level=level)

    def world_transforms_into(
        self,
        paths: List[String],
        output: MutSpan[Float64, _],
        time: TimeCode = .default,
    ) raises UsdError:
        """Evaluate ordered local-to-world matrices with one SDK transform cache.
        """
        _validate_time(time)
        if len(output) % 16 or len(output) // 16 != len(paths):
            raise UsdError(
                .invalid_argument, "World transform output extent mismatch"
            )
        var names = _StringsOwner(paths)
        _check(
            Int64(
                external_call["usdm_world_transforms", c_int](
                    self._handle,
                    names.handle,
                    time.value,
                    c_int(time.is_default),
                    output.unsafe_ptr(),
                    Int64(len(output)),
                )
            )
        )

    def world_transforms(
        self, paths: List[String], time: TimeCode = .default
    ) raises UsdError -> List[Float64]:
        """Return packed row-major local-to-world matrices in input path order.
        """
        if len(paths) > 9223372036854775807 // 16:
            raise UsdError(.invalid_argument, "World transform extent overflow")
        var output = List[Float64](length=len(paths) * 16, fill=0)
        self.world_transforms_into(paths, MutSpan(output), time)
        return output^

    def mesh(
        self, var path: String, time: TimeCode = .default
    ) raises UsdError -> MeshData:
        """Return independent mutable points and topology copied from one snapshot.
        """
        var snapshot = self.mesh_snapshot(path, time)
        return snapshot.materialize()


struct MeshSnapshot(Movable):
    """Move-only SDK-array owner with read-only, compiler-tracked native views.

    The stage can close or be edited after capture. This snapshot keeps its own
    array references. Views must not outlive or be used after moving their owner.
    Raw addresses are private; mutating SDK storage through unsafe pointers is
    outside this API. A snapshot is not used concurrently across threads.
    """

    var _handle: UInt64
    var _point_components: Int
    var _counts: Int
    var _indices: Int
    var _points_address: UInt64
    var _counts_address: UInt64
    var _indices_address: UInt64

    def __init__(
        out self, stage: Stage, path: String, time: TimeCode = .default
    ) raises UsdError:
        self = Self(stage, path, time, subdivision_level=0)

    def __init__(
        out self,
        stage: Stage,
        path: String,
        time: TimeCode = .default,
        *,
        subdivision_level: Int,
    ) raises UsdError:
        self._handle = 0
        self._point_components = 0
        self._counts = 0
        self._indices = 0
        self._points_address = 0
        self._counts_address = 0
        self._indices_address = 0
        _validate_time(time)
        var bytes = _c_bytes(path)
        if subdivision_level < 0 or subdivision_level > 6:
            raise UsdError(.invalid_argument, "Subdivision level must be 0..6")
        if subdivision_level:
            self._handle = external_call["usdm_mesh_bake", UInt64](
                stage._handle,
                bytes.unsafe_ptr(),
                time.value,
                c_int(time.is_default),
                c_int(subdivision_level),
            )
        else:
            self._handle = external_call["usdm_mesh_snapshot", UInt64](
                stage._handle,
                bytes.unsafe_ptr(),
                time.value,
                c_int(time.is_default),
            )
        if not self._handle:
            raise _error()
        var metadata = Array[UInt64, 6]()
        var status = external_call["usdm_mesh_metadata", c_int](
            self._handle, metadata.unsafe_ptr(), Int64(6)
        )
        if status < 0:
            var failure = _error()
            external_call["usdm_mesh_close", NoneType](self._handle)
            self._handle = 0
            raise failure^
        self._point_components = Int(metadata[0])
        self._counts = Int(metadata[1])
        self._indices = Int(metadata[2])
        self._points_address = metadata[3]
        self._counts_address = metadata[4]
        self._indices_address = metadata[5]

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self._point_components = move._point_components
        self._counts = move._counts
        self._indices = move._indices
        self._points_address = move._points_address
        self._counts_address = move._counts_address
        self._indices_address = move._indices_address

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_mesh_close", NoneType](self._handle)

    def _size(self, kind: Int) raises UsdError -> Int:
        if kind == 0:
            return self._point_components
        if kind == 1:
            return self._counts
        return self._indices

    def point_count(self) raises UsdError -> Int:
        """Number of points, not of components."""
        return self._size(0) // 3

    def face_count(self) raises UsdError -> Int:
        """Number of polygons."""
        return self._size(1)

    def points(self) raises UsdError -> ImmSpan[Float32, origin_of(self)]:
        """Borrow packed local XYZ points."""
        var count = self._size(0)
        var address = self._points_address
        var pointer = Pointer[Float32, origin_of(self)](
            unsafe_from_address=Int(address)
        )
        return ImmSpan(unsafe_ptr=pointer, length=count)

    def face_vertex_counts(
        self,
    ) raises UsdError -> ImmSpan[Int32, origin_of(self)]:
        """Borrow the vertex count per polygon."""
        var count = self._size(1)
        var address = self._counts_address
        var pointer = Pointer[Int32, origin_of(self)](
            unsafe_from_address=Int(address)
        )
        return ImmSpan(unsafe_ptr=pointer, length=count)

    def face_vertex_indices(
        self,
    ) raises UsdError -> ImmSpan[Int32, origin_of(self)]:
        """Borrow the point indices of all polygons."""
        var count = self._size(2)
        var address = self._indices_address
        var pointer = Pointer[Int32, origin_of(self)](
            unsafe_from_address=Int(address)
        )
        return ImmSpan(unsafe_ptr=pointer, length=count)

    def copy_into(
        self,
        points: MutSpan[Float32, _],
        counts: MutSpan[Int32, _],
        indices: MutSpan[Int32, _],
    ) raises UsdError:
        """Write to exact-sized, disjoint caller buffers; validate before any write.
        """
        _check(
            Int64(
                external_call["usdm_mesh_copy", c_int](
                    self._handle,
                    points.unsafe_ptr(),
                    Int64(len(points)),
                    counts.unsafe_ptr(),
                    Int64(len(counts)),
                    indices.unsafe_ptr(),
                    Int64(len(indices)),
                )
            )
        )

    def materialize(self) raises UsdError -> MeshData:
        """Copy points and topology into independent, mutable lists."""
        var points = List[Float32](length=self._size(0), fill=0)
        var counts = List[Int32](length=self._size(1), fill=0)
        var indices = List[Int32](length=self._size(2), fill=0)
        self.copy_into(MutSpan(points), MutSpan(counts), MutSpan(indices))
        return MeshData(points^, counts^, indices^)


struct _ArrayOwner(Movable):
    var handle: UInt64

    def __init__(out self, handle: UInt64):
        self.handle = handle

    def __init__(out self, *, deinit move: Self):
        self.handle = move.handle

    def __deinit__(deinit self):
        external_call["usdm_array_close", NoneType](self.handle)
