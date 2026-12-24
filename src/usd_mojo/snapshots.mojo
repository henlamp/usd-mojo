# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Bounded change invalidation and frozen, owned scenes for runtime handoff."""
from std.ffi import c_int, external_call
from std.collections import Array, ImmSpan
from std.memory import Pointer
from .stage import Stage, TimeCode, _validate_time
from .errors import UsdError
from .value import Value
from ._bridge import (
    _c_bytes,
    _take_strings,
    _StringsOwner,
    _take_value,
    _error,
    _check,
)


@fieldwise_init
struct ChangeSet(Copyable):
    """Changes since the last poll.

    `resynced` paths changed their structure including descendants, `changed`
    paths only their data. With `all_dirty` both lists are empty and everything
    must be refreshed.
    """

    var generation: UInt64
    var all_dirty: Bool
    var resynced: List[String]
    var changed: List[String]


struct _ChangeOwner(Movable):
    var handle: UInt64

    def __init__(out self, stage: Stage) raises UsdError:
        self.handle = external_call["usdm_changes", UInt64](stage._handle)
        if not self.handle:
            raise _error()

    def __init__(out self, *, deinit move: Self):
        self.handle = move.handle

    def __deinit__(deinit self):
        external_call["usdm_changes_close", NoneType](self.handle)


def poll_changes(mut stage: Stage) raises UsdError -> ChangeSet:
    """Read notices since the last poll. all_dirty requires a full refresh.

    Generation counts SDK notices, not edit transactions. Notice buffering is
    bounded at 8192 paths; a lost history requests a full refresh. Runtime
    caches have independent generation cursors and do not consume this poll.
    """
    var native = _ChangeOwner(stage)
    var info = Array[UInt64, 2]()
    _check(
        Int64(
            external_call["usdm_changes_info", c_int](
                native.handle, info.unsafe_ptr(), Int64(2)
            )
        )
    )
    var resynced = _take_strings(
        external_call["usdm_changes_paths", UInt64](native.handle, c_int(0))
    )
    var changed = _take_strings(
        external_call["usdm_changes_paths", UInt64](native.handle, c_int(1))
    )
    var result = ChangeSet(info[0], Bool(info[1]), resynced^, changed^)
    _check(Int64(external_call["usdm_changes_ack", c_int](stage._handle)))
    return result^


struct SceneSnapshot(Movable):
    """Frozen working set with contiguous, borrowed float64 world matrices.

    Captures session opinions and selected variants/payloads. Original layer
    provenance remains on the source Stage. The snapshot owns CPU storage;
    transferring it to a GPU belongs to the runtime adapter.
    Unregistered metadata requires its schema plugin or an explicit population
    mask excluding those objects; flattening must not silently discard it.
    """

    var _handle: UInt64
    var generation: UInt64
    var _count: Int
    var _address: UInt64

    def __init__(
        out self, stage: Stage, time: TimeCode = .default
    ) raises UsdError:
        self._handle = 0
        self.generation = 0
        self._count = 0
        self._address = 0
        _validate_time(time)
        self._handle = external_call["usdm_scene_snapshot", UInt64](
            stage._handle, time.value, c_int(time.is_default)
        )
        if not self._handle:
            raise _error()
        var info = Array[UInt64, 3]()
        var status = external_call["usdm_scene_info", c_int](
            self._handle, info.unsafe_ptr(), Int64(3)
        )
        if status < 0:
            var error = _error()
            external_call["usdm_scene_close", NoneType](self._handle)
            self._handle = 0
            raise error^
        self.generation = info[0]
        self._count = Int(info[1])
        self._address = info[2]

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self.generation = move.generation
        self._count = move._count
        self._address = move._address

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_scene_close", NoneType](self._handle)

    def _paths(self, kind: Int) raises UsdError -> List[String]:
        return _take_strings(
            external_call["usdm_scene_paths", UInt64](self._handle, c_int(kind))
        )

    def paths(self) raises UsdError -> List[String]:
        """Prim paths in traversal order, aligned with `types` and `transforms`.
        """
        return self._paths(0)

    def types(self) raises UsdError -> List[String]:
        """Prim type name per path."""
        return self._paths(1)

    def prototypes(self) raises UsdError -> List[String]:
        """Prototype path per prim, or an empty string if it is no instance."""
        return self._paths(2)

    def transforms(self) -> ImmSpan[Float64, origin_of(self)]:
        """Borrow 16 row-major world matrix values per path."""
        return ImmSpan(
            unsafe_ptr=Pointer[Float64, origin_of(self)](
                unsafe_from_address=Int(self._address)
            ),
            length=self._count,
        )

    def value(
        self, path: String, name: String, time: TimeCode = .default
    ) raises UsdError -> Value:
        """Read an attribute from the frozen scene."""
        _validate_time(time)
        var p = _c_bytes(path)
        var n = _c_bytes(name)
        return _take_value(
            external_call["usdm_scene_value", UInt64](
                self._handle,
                p.unsafe_ptr(),
                n.unsafe_ptr(),
                time.value,
                c_int(time.is_default),
            )
        )

    def export(self, filename: String) raises UsdError:
        """Write the frozen, flattened scene to a file."""
        var p = _c_bytes(filename)
        _check(
            Int64(
                external_call["usdm_scene_export", c_int](
                    self._handle, p.unsafe_ptr()
                )
            )
        )


@fieldwise_init
struct SceneUpdate(Copyable):
    """Dirty composed prim paths; rebuilt indicates changed topology or notice overflow.
    """

    var generation: UInt64
    var rebuilt: Bool
    var dirty_prims: List[String]


struct RuntimeSceneCache(Movable):
    """Live transform cache with incremental invalidation and retained stage identity.
    """

    var _handle: UInt64
    var _generation: UInt64
    var _count: Int
    var _address: UInt64
    var _needs_rebuild: Bool

    def __init__(
        out self,
        stage: Stage,
        time: TimeCode = .default,
        *,
        include_instance_proxies: Bool = False,
    ) raises UsdError:
        self._handle = 0
        self._generation = 0
        self._count = 0
        self._address = 0
        self._needs_rebuild = False
        _validate_time(time)
        self._handle = external_call["usdm_runtime_open", UInt64](
            stage._handle,
            time.value,
            c_int(time.is_default),
            c_int(include_instance_proxies),
        )
        if not self._handle:
            raise _error()
        try:
            self._sync()
        except e:
            external_call["usdm_runtime_close", NoneType](self._handle)
            self._handle = 0
            raise e^

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self._generation = move._generation
        self._count = move._count
        self._address = move._address
        self._needs_rebuild = move._needs_rebuild

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_runtime_close", NoneType](self._handle)

    def _sync(mut self) raises UsdError:
        var info = Array[UInt64, 3]()
        _check(
            Int64(
                external_call["usdm_runtime_info", c_int](
                    self._handle, info.unsafe_ptr(), Int64(3)
                )
            )
        )
        self._generation = info[0]
        self._count = Int(info[1])
        self._address = info[2]

    def paths(self) raises UsdError -> List[String]:
        """Return ordered composed prim paths."""
        return _take_strings(
            external_call["usdm_runtime_names", UInt64](self._handle, c_int(0))
        )

    def types(self) raises UsdError -> List[String]:
        """Return corresponding prim type names."""
        return _take_strings(
            external_call["usdm_runtime_names", UInt64](self._handle, c_int(1))
        )

    def geometry_sources(self) raises UsdError -> List[String]:
        """Aligned mesh-source paths; repeated instance proxies share a prototype key.
        """
        return _take_strings(
            external_call["usdm_runtime_names", UInt64](self._handle, c_int(2))
        )

    def transforms(self) -> ImmSpan[Float64, origin_of(self)]:
        """Borrow packed matrices until the cache is refreshed."""
        return ImmSpan(
            unsafe_ptr=Pointer[Float64, origin_of(self)](
                unsafe_from_address=Int(self._address)
            ),
            length=self._count,
        )

    def apply_changes(
        mut self, stage: Stage, changes: ChangeSet, time: TimeCode = .default
    ) raises UsdError -> SceneUpdate:
        """Refresh at the supplied current generation; include extra dirty paths.

        The stage's retained history prevents incomplete notices hiding edits.
        """
        _validate_time(time)
        var changed = _StringsOwner(changes.changed)
        var resynced = _StringsOwner(changes.resynced)
        return self._finish_update(
            external_call["usdm_runtime_refresh", UInt64](
                self._handle,
                stage._handle,
                changed.handle,
                resynced.handle,
                changes.generation,
                c_int(changes.all_dirty or self._needs_rebuild),
                time.value,
                c_int(time.is_default),
            )
        )

    def _finish_update(mut self, handle: UInt64) raises UsdError -> SceneUpdate:
        try:
            var data = _take_strings(handle)
            self._sync()
            if len(data) == 0:
                raise UsdError(.internal, "Invalid runtime change result")
            var paths = List[String]()
            for i in range(1, len(data)):
                paths.append(data[i])
            self._needs_rebuild = False
            return SceneUpdate(self._generation, data[0] == "1", paths^)
        except e:
            self._needs_rebuild = True
            # Native capture may already have replaced the packed allocation.
            # Refresh its address even if converting the result failed.
            try:
                self._sync()
            except:
                self._address = 0
                self._count = 0
            raise e^

    def refresh(
        mut self, mut stage: Stage, time: TimeCode = .default
    ) raises UsdError -> SceneUpdate:
        """Refresh from this cache's generation without consuming stage notices.
        """
        _validate_time(time)
        return self._finish_update(
            external_call["usdm_runtime_refresh_current", UInt64](
                self._handle,
                stage._handle,
                c_int(self._needs_rebuild),
                time.value,
                c_int(time.is_default),
            )
        )
