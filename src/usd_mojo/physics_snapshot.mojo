# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Frozen descriptors from the official USD physics parser."""
from std.ffi import c_int, external_call
from .errors import UsdError
from .stage import Stage
from .value import Value
from ._bridge import (
    _c_bytes,
    _check,
    _error,
    _take_strings,
    _take_value,
    _StringsOwner,
)


@fieldwise_init
struct PhysicsDescriptor(Copyable):
    """Object identity in a parsed scene; kind disambiguates a prim with multiple roles.
    """

    var path: String
    var kind: String
    var valid: Bool


@fieldwise_init
struct PhysicsIssue(Copyable):
    """Authored input that the SDK parser replaced or ignored silently.

    An `error` marks a descriptor that contradicts the input: `unknown_axis`,
    `missing_joint_target`, `multiple_joint_targets`, `one_sided_limit`,
    `unknown_drive_type`, `ignored_material`, `negative_gravity`,
    `skipped_instancer` or `parsed_prototype`. A `warning` marks input without effect:
    `zero_quaternion` or `ignored_joint_api`.
    """

    var path: String
    var property: String
    var severity: String
    var code: String
    var message: String


struct PhysicsSnapshot(Movable):
    """Batched official SDK physics parsing at default time.

    Owns descriptors including connectivity, resolved shape frames, limits,
    drives, collision groups and authored mass data. Values retain USD units;
    no physics simulation or mass derivation is performed.
    """

    var _handle: UInt64

    def __init__(
        out self, stage: Stage, *, check_issues: Bool = False
    ) raises UsdError:
        """Parse the whole stage; `check_issues` enables `issues`."""
        self = Self(
            stage,
            [String("/")],
            List[String](),
            check_issues=check_issues,
        )

    def __init__(
        out self,
        stage: Stage,
        include_paths: List[String],
        exclude_paths: List[String],
        *,
        check_issues: Bool = False,
    ) raises UsdError:
        """Parse selected composed subtrees, excluding specified paths.

        An include path without a prim raises `not_found`.

        `check_issues` compares the input with the parser's result for `issues`.
        """
        self._handle = 0
        var roots = _StringsOwner(include_paths)
        var excludes = _StringsOwner(exclude_paths)
        self._handle = external_call["usdm_parsed_physics_open", UInt64](
            stage._handle, roots.handle, excludes.handle
        )
        if not self._handle:
            raise _error()
        if check_issues:
            try:
                _check(
                    Int64(
                        external_call["usdm_parsed_physics_check", c_int](
                            self._handle, stage._handle
                        )
                    )
                )
            except e:
                external_call["usdm_parsed_physics_close", NoneType](
                    self._handle
                )
                self._handle = 0
                raise e^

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

    def issues(self) raises UsdError -> List[PhysicsIssue]:
        """Return input the parser reinterpreted, ordered by path and property.

        Descriptors keep the SDK's values and validity. An unknown axis is
        parsed as X, a joint to a missing prim as a joint to the world, a
        revolute or cone limit with one bound as disabled and an unknown drive
        type as force. Only the first joint target is parsed. A zero quaternion
        becomes no rotation; limits and drives that the joint type does not
        read are ignored. Negative finite gravity stays negative although the
        schema defines it as a request for earth gravity. A bound or inherited
        physics material is ignored if the collider has no MaterialBindingAPI.
        Transform rotations of ancestors and joint targets are included, also
        outside the selected subtrees.

        Raises unless the snapshot was created with `check_issues=True`.
        """
        var data = _take_strings(
            external_call["usdm_parsed_physics_issues", UInt64](self._handle)
        )
        if len(data) % 5:
            raise UsdError(.internal, "Invalid physics issue snapshot")
        var result = List[PhysicsIssue](capacity=len(data) // 5)
        for i in range(0, len(data), 5):
            result.append(
                PhysicsIssue(
                    data[i], data[i + 1], data[i + 2], data[i + 3], data[i + 4]
                )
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
