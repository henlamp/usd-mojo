# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Resolved schema properties, relationships and connections at one time."""
from std.ffi import c_int, external_call
from .errors import UsdError
from .stage import Stage, TimeCode, _validate_time
from .value import Value
from ._bridge import (
    _c_bytes,
    _error,
    _take_strings,
    _take_value,
    _StringsOwner,
)


struct SchemaSnapshot(Movable):
    """Own resolved values independently of a stage, including schema fallbacks.

    Missing/blocked values are listed explicitly. Shader, light, render, physics,
    curve, subdivision, skeleton and plugin properties use their USD names.
    Reading properties does not evaluate a renderer, simulator or tessellator.
    """

    var _handle: UInt64

    def __init__(
        out self, stage: Stage, path: String, time: TimeCode = .default
    ) raises UsdError:
        self._handle = 0
        _validate_time(time)
        var p = _c_bytes(path)
        self._handle = external_call["usdm_schema_snapshot", UInt64](
            stage._handle, p.unsafe_ptr(), time.value, c_int(time.is_default)
        )
        if not self._handle:
            raise _error()

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle

    def __init__(out self, batch: SchemaBatch, index: Int) raises UsdError:
        """Create an independent snapshot from the frozen batch."""
        self._handle = external_call["usdm_schema_batch_item", UInt64](
            batch._handle, Int64(index)
        )
        if not self._handle:
            raise _error()

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_schema_close", NoneType](self._handle)

    def _names(self, kind: Int) raises UsdError -> List[String]:
        return _take_strings(
            external_call["usdm_schema_names", UInt64](
                self._handle, c_int(kind)
            )
        )

    def attributes(self) raises UsdError -> List[String]:
        """All attribute names, including schema fallbacks."""
        return self._names(0)

    def missing_values(self) raises UsdError -> List[String]:
        """Names of the attributes without a value at the captured time."""
        return self._names(1)

    def relationships(self) raises UsdError -> List[String]:
        """All relationship names."""
        return self._names(2)

    def value(self, name: String) raises UsdError -> Value:
        """Resolved value; an attribute without one raises `not_found`."""
        var n = _c_bytes(name)
        return _take_value(
            external_call["usdm_schema_value", UInt64](
                self._handle, n.unsafe_ptr()
            )
        )

    def _paths(self, name: String, kind: Int) raises UsdError -> List[String]:
        var n = _c_bytes(name)
        return _take_strings(
            external_call["usdm_schema_paths", UInt64](
                self._handle, n.unsafe_ptr(), c_int(kind)
            )
        )

    def targets(self, name: String) raises UsdError -> List[String]:
        """Forwarded relationship targets."""
        return self._paths(name, 0)

    def connections(self, name: String) raises UsdError -> List[String]:
        """Direct attribute connections, which are not followed."""
        return self._paths(name, 1)


struct SchemaBatch(Movable, Sized):
    """Freeze resolved attributes and relationships for ordered prim paths.

    One native traversal captures all requested prims at the given time. The
    stage and batch may be destroyed before consumers use an owned item.
    """

    var _handle: UInt64
    var _count: Int

    def __init__(
        out self, stage: Stage, paths: List[String], time: TimeCode = .default
    ) raises UsdError:
        self._handle = 0
        self._count = len(paths)
        _validate_time(time)
        var names = _StringsOwner(paths)
        self._handle = external_call["usdm_schema_batch", UInt64](
            stage._handle, names.handle, time.value, c_int(time.is_default)
        )
        if not self._handle:
            raise _error()

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self._count = move._count

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_schema_batch_close", NoneType](self._handle)

    def __len__(self) -> Int:
        return self._count

    def _names(self, kind: Int) raises UsdError -> List[String]:
        return _take_strings(
            external_call["usdm_schema_batch_names", UInt64](
                self._handle, c_int(kind)
            )
        )

    def paths(self) raises UsdError -> List[String]:
        """Return captured paths in the requested order."""
        return self._names(0)

    def types(self) raises UsdError -> List[String]:
        """Return corresponding composed prim type names."""
        return self._names(1)

    def snapshot(self, index: Int) raises UsdError -> SchemaSnapshot:
        """Return an independently owned item without querying the stage."""
        return SchemaSnapshot(self, index)


def schema_properties(
    name: String, *, api: Bool = False
) raises UsdError -> List[String]:
    """Property names of a typed schema, or of an API schema with `api=True`."""
    var n = _c_bytes(name)
    return _take_strings(
        external_call["usdm_schema_definition", UInt64](
            n.unsafe_ptr(), c_int(api)
        )
    )
