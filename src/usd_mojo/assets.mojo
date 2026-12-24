# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Dependency discovery, resolver-backed buffers and SDK USDZ packaging."""
from std.collections import Array, ImmSpan
from std.ffi import c_int, external_call
from std.memory import Pointer
from .stage import Stage
from .resolver import ResolverContext
from .errors import UsdError
from ._bridge import _StringsOwner, _c_bytes, _error, _check, _take_strings


@fieldwise_init
struct AssetDependency(Copyable):
    """One dependency; `kind` is `layer`, `asset` or `unresolved`."""

    var kind: String
    var path: String


def dependencies(stage: Stage) raises UsdError -> List[AssetDependency]:
    """Discover saved layer/asset dependencies; report unresolved paths separately.
    """
    var fields = _take_strings(
        external_call["usdm_dependencies", UInt64](stage._handle)
    )
    if len(fields) % 2:
        raise UsdError(.internal, "Invalid dependency snapshot")
    var result = List[AssetDependency](capacity=len(fields) // 2)
    for i in range(0, len(fields), 2):
        result.append(AssetDependency(fields[i], fields[i + 1]))
    return result^


@fieldwise_init
struct LayerDependency(Copyable):
    """One direct dependency of a layer.

    `kind` is `sublayer`, `reference`, `payload`, `asset` or `clip_template`.
    `path` is the authored text. `identifier` is that path after expression
    evaluation, anchored to the layer; it is empty if evaluation failed.
    `resolved` is empty if nothing was found. A clip template names a pattern
    and is never resolved.
    """

    var kind: String
    var path: String
    var identifier: String
    var resolved: String


def _layer_dependencies(
    var filename: String, context: UInt64
) raises UsdError -> List[LayerDependency]:
    var name = _c_bytes(filename)
    var fields = _take_strings(
        external_call["usdm_layer_dependencies", UInt64](
            name.unsafe_ptr(), context
        )
    )
    if len(fields) % 4:
        raise UsdError(.internal, "Invalid layer dependency snapshot")
    var result = List[LayerDependency](capacity=len(fields) // 4)
    for i in range(0, len(fields), 4):
        result.append(
            LayerDependency(
                fields[i], fields[i + 1], fields[i + 2], fields[i + 3]
            )
        )
    return result^


def layer_dependencies(
    var filename: String,
) raises UsdError -> List[LayerDependency]:
    """List what one layer file refers to, without opening a stage.

    Only this layer is read; its dependencies are resolved but not opened, so
    missing files are reported instead of failing. All variants are covered.
    Deleted list items and references within the layer are left out. Entries are
    unique and sorted. Expressions use the variables of this layer alone.
    """
    return _layer_dependencies(filename^, 0)


def layer_dependencies(
    var filename: String, context: ResolverContext
) raises UsdError -> List[LayerDependency]:
    """Resolve in the context that will also be used to open the stage."""
    return _layer_dependencies(filename^, context._handle)


def export_usdz(stage: Stage, filename: String) raises UsdError:
    """Package saved layers/assets. Refuse unsaved edits or an existing output.
    """
    var p = _c_bytes(filename)
    _check(
        Int64(external_call["usdm_usdz", c_int](stage._handle, p.unsafe_ptr()))
    )


struct AssetBatch(Movable):
    """Bounded resolver-backed raw asset buffers anchored to the root layer.

    Duplicate resolved assets share storage. The byte budget counts unique
    assets. Parallel loading is opt-in; buffers live until this owner closes.
    Backing assets must not be modified while their buffers are borrowed.
    This does not decode textures or recursively traverse dependencies.
    """

    var _handle: UInt64

    def __init__(
        out self,
        stage: Stage,
        paths: List[String],
        *,
        byte_budget: Int = 268435456,
        parallel: Bool = False,
    ) raises UsdError:
        self._handle = 0
        if byte_budget < 0:
            raise UsdError(.invalid_argument, "Negative asset byte budget")
        var names = _StringsOwner(paths)
        self._handle = external_call["usdm_asset_batch_open", UInt64](
            stage._handle, names.handle, UInt64(byte_budget), c_int(parallel)
        )
        if not self._handle:
            raise _error()

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_asset_batch_close", NoneType](self._handle)

    def resolved_paths(self) raises UsdError -> List[String]:
        """Resolved path per requested asset, in request order."""
        return _take_strings(
            external_call["usdm_asset_batch_names", UInt64](self._handle)
        )

    def bytes(
        self, index: Int
    ) raises UsdError -> ImmSpan[UInt8, origin_of(self)]:
        """Borrow the raw bytes of the asset at this request index."""
        var data = Array[UInt64, 2]()
        _check(
            Int64(
                external_call["usdm_asset_batch_info", c_int](
                    self._handle, Int64(index), data.unsafe_ptr()
                )
            )
        )
        return ImmSpan(
            unsafe_ptr=Pointer[UInt8, origin_of(self)](
                unsafe_from_address=Int(data[0])
            ),
            length=Int(data[1]),
        )
