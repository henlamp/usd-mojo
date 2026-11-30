# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Frozen descriptors from the official USD physics parser."""
from std.ffi import c_int, external_call
from .errors import UsdError
from .stage import Stage
from .value import Value
from ._bridge import _c_bytes, _error, _take_strings, _take_value, _StringsOwner


@fieldwise_init
struct PhysicsDescriptor(Copyable):
    """Object identity in a parsed scene; kind disambiguates a prim with multiple roles.
    """

    var path: String
    var kind: String
    var valid: Bool


struct PhysicsSnapshot(Movable):
    """Batched official SDK physics parsing at default time.

    Owns descriptors including connectivity, resolved shape frames, limits,
    drives, collision groups and authored mass data. Values retain USD units;
    no physics simulation or mass derivation is performed.
    """

    var _handle: UInt64

    def __init__(out self, stage: Stage) raises UsdError:
        self = Self(stage, [String("/")], List[String]())

    def __init__(
        out self,
        stage: Stage,
        include_paths: List[String],
        exclude_paths: List[String],
    ) raises UsdError:
        """Parse selected composed subtrees, excluding specified paths."""
        self._handle = 0
        var roots = _StringsOwner(include_paths)
        var excludes = _StringsOwner(exclude_paths)
        self._handle = external_call["usdm_parsed_physics_open", UInt64](
            stage._handle, roots.handle, excludes.handle
        )
        if not self._handle:
            raise _error()

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_parsed_physics_close", NoneType](self._handle)

    def descriptors(self) raises UsdError -> List[PhysicsDescriptor]:
        """Return stable snapshot order and SDK validity for every object."""
        var data = _take_strings(
            external_call["usdm_parsed_physics_descriptors", UInt64](
                self._handle
            )
        )
        if len(data) % 3:
            raise UsdError(.internal, "Invalid descriptor catalog")
        var result = List[PhysicsDescriptor](capacity=len(data) // 3)
        for i in range(0, len(data), 3):
            result.append(
                PhysicsDescriptor(data[i], data[i + 1], data[i + 2] == "1")
            )
        return result^

    def field_names(self, index: Int) raises UsdError -> List[String]:
        """Return typed numerical/token fields available for the descriptor."""
        return _take_strings(
            external_call["usdm_parsed_physics_names", UInt64](
                self._handle, Int64(index), c_int(0)
            )
        )

    def link_names(self, index: Int) raises UsdError -> List[String]:
        """Return relationship groups available for the descriptor."""
        return _take_strings(
            external_call["usdm_parsed_physics_names", UInt64](
                self._handle, Int64(index), c_int(1)
            )
        )

    def value(self, index: Int, name: String) raises UsdError -> Value:
        """Read an owned typed field without accessing the original stage."""
        var n = _c_bytes(name)
        return _take_value(
            external_call["usdm_parsed_physics_value", UInt64](
                self._handle, Int64(index), n.unsafe_ptr()
            )
        )

    def links(self, index: Int, name: String) raises UsdError -> List[String]:
        """Read resolved prim paths for a relationship group."""
        var n = _c_bytes(name)
        return _take_strings(
            external_call["usdm_parsed_physics_links", UInt64](
                self._handle, Int64(index), n.unsafe_ptr()
            )
        )
