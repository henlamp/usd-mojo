# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""One attribute of many prims as a packed array, also for vendor schemas.

Vendor data such as `physxJoint:maxJointVelocity` needs no registered schema. Find
the prims with `find_prims`, see what they author with `property_names`, then read
and write whole columns.
"""
from std.collections import Array, ImmSpan
from std.ffi import c_int, external_call
from .arrays import _component_kind
from .stage import Stage, TimeCode, _validate_time
from .errors import UsdError
from ._bridge import (
    _c_bytes,
    _check,
    _error,
    _packed_metadata,
    _StringsOwner,
    _take_strings,
    _unsafe_packed_view,
)


def find_prims(
    stage: Stage,
    root: String = "/",
    *,
    type_name: String = "",
    schema: String = "",
    property: String = "",
    include_instance_proxies: Bool = False,
) raises UsdError -> List[String]:
    """Paths below `root` that meet every given criterion, in traversal order.

    `type_name` includes derived types if the SDK knows it, and compares the name
    otherwise. `schema` is an applied API schema, registered or not; without an
    instance name it matches every instance. `property` is an authored property,
    or a namespace if it ends with a colon, as in `physxJoint:`.
    """
    var r = _c_bytes(root)
    var t = _c_bytes(type_name)
    var s = _c_bytes(schema)
    var p = _c_bytes(property)
    return _take_strings(
        external_call["usdm_find_prims", UInt64](
            stage._handle,
            r.unsafe_ptr(),
            t.unsafe_ptr(),
            s.unsafe_ptr(),
            p.unsafe_ptr(),
            c_int(include_instance_proxies),
        )
    )


def property_names(
    stage: Stage, paths: List[String], namespace: String = ""
) raises UsdError -> List[String]:
    """Sorted names of all properties that these prims author.

    `namespace`, for example `physxJoint:`, limits the names. Compare the result
    with the names an importer understands, so that it can report the others.
    """
    var names = _StringsOwner(paths)
    var n = _c_bytes(namespace)
    return _take_strings(
        external_call["usdm_property_union", UInt64](
            stage._handle, names.handle, n.unsafe_ptr()
        )
    )


struct AttributeColumn(Movable, Sized):
    """Resolved values of one attribute for ordered prims, in owned storage.

    There is one row per path. `states` tells an authored value from a schema
    fallback and a missing one; a missing number is NaN, or 0 for integers and
    booleans. `type_name` is the expected USD type and another one raises
    `type_mismatch`, so a column has one component type. With an array type a row
    has any number of elements. The type `rel` reads relationship targets.
    """

    var _handle: UInt64
    var _info: Array[UInt64, 8]
    var type_name: String

    def __init__(
        out self,
        stage: Stage,
        paths: List[String],
        name: String,
        type_name: String,
        time: TimeCode = .default,
    ) raises UsdError:
        self._handle = 0
        self.type_name = type_name
        _validate_time(time)
        var names = _StringsOwner(paths)
        var n = _c_bytes(name)
        var t = _c_bytes(type_name)
        var handle = external_call["usdm_column_open", UInt64](
            stage._handle,
            names.handle,
            n.unsafe_ptr(),
            t.unsafe_ptr(),
            time.value,
            c_int(time.is_default),
        )
        self._info = _packed_metadata[
            8, "usdm_column_info", "usdm_column_close"
        ](handle)
        self._handle = handle

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self._info = move._info^
        self.type_name = move.type_name^

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_column_close", NoneType](self._handle)

    def __len__(self) -> Int:
        return Int(self._info[1])

    def states(self) -> ImmSpan[Int32, origin_of(self)]:
        """Per row 0 for no value, 1 for a schema fallback, 2 for an authored
        value.

        A blocked attribute has no value. An empty array is a value.
        """
        return _unsafe_packed_view[.int32, 8, origin_of(self)](self._info, 0)

    def offsets(self) -> ImmSpan[Int64, origin_of(self)]:
        """Row boundaries counted in elements, one more than there are rows."""
        return _unsafe_packed_view[.int64, 8, origin_of(self)](self._info, 1)

    def components_per_element(self) -> Int:
        """Width of one element, for example 3 for `float3`."""
        return Int(self._info[7])

    def view[
        dtype: DType
    ](self) raises UsdError -> ImmSpan[Scalar[dtype], origin_of(self)]:
        """Borrow the packed components; `dtype` must match the USD type.

        Booleans are UInt8. Quaternions are ordered WXYZ.
        """
        comptime kind = _component_kind[dtype]()
        if kind == 0 or self._info[6] != UInt64(kind):
            raise UsdError(
                .type_mismatch,
                String(
                    "Requested dtype differs from USD type ", self.type_name
                ),
            )
        return _unsafe_packed_view[dtype, 8, origin_of(self)](self._info, 2)

    def texts(self) raises UsdError -> List[String]:
        """Elements of a text, token, asset or `rel` column; a missing text is
        empty.
        """
        return _take_strings(
            external_call["usdm_column_texts", UInt64](self._handle)
        )


struct ColumnWriter(Movable, Sized):
    """Write one numeric attribute of ordered prims again and again.

    For state that changes every step, such as `physics:velocity` or
    `state:angular:physics:position`. Paths and types are checked once; every
    `write` then authors all rows as one change into the stage's edit target.
    Missing attributes are created. The API schema that owns the attribute has to
    be applied separately.
    """

    var _handle: UInt64
    var _count: Int

    def __init__(
        out self,
        stage: Stage,
        paths: List[String],
        name: String,
        type_name: String,
    ) raises UsdError:
        self._handle = 0
        self._count = len(paths)
        var names = _StringsOwner(paths)
        var n = _c_bytes(name)
        var t = _c_bytes(type_name)
        self._handle = external_call["usdm_column_writer_open", UInt64](
            stage._handle, names.handle, n.unsafe_ptr(), t.unsafe_ptr()
        )
        if not self._handle:
            raise _error()

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self._count = move._count

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_column_writer_close", NoneType](self._handle)

    def __len__(self) -> Int:
        return self._count

    def write[
        dtype: DType
    ](
        mut self,
        mut stage: Stage,
        values: ImmSpan[Scalar[dtype], _],
        time: TimeCode = .default,
    ) raises UsdError:
        """Author packed components, row by row; `dtype` must match the USD type.

        The first write to an edit target raises if a stronger opinion hides a
        value. Default values have no effect at time codes if there are samples.
        """
        comptime kind = _component_kind[dtype]()
        if kind == 0:
            raise UsdError(.unsupported, "Unsupported column component dtype")
        _validate_time(time)
        _check(
            Int64(
                external_call["usdm_column_writer_write", c_int](
                    self._handle,
                    stage._handle,
                    values.unsafe_ptr(),
                    Int64(len(values)),
                    UInt64(kind),
                    time.value,
                    c_int(time.is_default),
                )
            )
        )
