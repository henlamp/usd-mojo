# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Packed subtree geometry and per-instance transforms, with owned native storage."""
from std.collections import Array, ImmSpan
from std.ffi import c_int, external_call
from .stage import Stage, TimeCode, _validate_time
from .errors import UsdError
from ._bridge import (
    _c_bytes,
    _packed_metadata,
    _unsafe_packed_view,
    _take_strings,
)


struct MeshBatch(Movable):
    """Flatten composed mesh topology once; instance proxies share geometry.

    Matrices and source indices follow paths(); separate surface indices retain
    instance-specific inherited primvars without duplicating topology.
    Face indices are local to each geometry. Parallel extraction is opt-in and
    uses the SDK's read-only work scheduler; callers must not mutate the stage
    or its shared layers during capture.
    """

    var _handle: UInt64
    var _info: Array[UInt64, 34]

    def __init__(
        out self,
        stage: Stage,
        root: String = "/",
        time: TimeCode = .default,
        *,
        include_instance_proxies: Bool = True,
        parallel: Bool = False,
        include_surface_data: Bool = False,
        include_materials: Bool = False,
        material_purpose: String = "",
    ) raises UsdError:
        """`material_purpose` is empty for all purposes, `preview`, `full` or
        `physics`.
        """
        self._handle = 0
        _validate_time(time)
        var bytes = _c_bytes(root)
        var purpose = _c_bytes(material_purpose)
        var handle = external_call["usdm_mesh_batch_open", UInt64](
            stage._handle,
            bytes.unsafe_ptr(),
            time.value,
            c_int(time.is_default),
            c_int(include_instance_proxies),
            c_int(parallel),
            c_int(include_surface_data),
            c_int(include_materials),
            purpose.unsafe_ptr(),
        )
        self._info = _packed_metadata[
            34, "usdm_mesh_batch_info", "usdm_mesh_batch_close"
        ](handle)
        self._handle = handle

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self._info = move._info^

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_mesh_batch_close", NoneType](self._handle)

    def _names(self, kind: Int) raises UsdError -> List[String]:
        return _take_strings(
            external_call["usdm_mesh_batch_names", UInt64](
                self._handle, c_int(kind)
            )
        )

    def paths(self) raises UsdError -> List[String]:
        """Mesh instance paths in traversal order."""
        return self._names(0)

    def sources(self) raises UsdError -> List[String]:
        """Unique geometry-source keys (prototype paths are snapshot-local)."""
        return self._names(1)

    def _view[
        dtype: DType
    ](self, index: Int) -> ImmSpan[Scalar[dtype], origin_of(self)]:
        return _unsafe_packed_view[dtype, 34, origin_of(self)](
            self._info, index
        )

    def points(self) -> ImmSpan[Float32, origin_of(self)]:
        """Packed local XYZ points in source order."""
        return self._view[.float32](0)

    def face_counts(self) -> ImmSpan[Int32, origin_of(self)]:
        """Vertices per face for all sources, in source order."""
        return self._view[.int32](1)

    def face_indices(self) -> ImmSpan[Int32, origin_of(self)]:
        """Indices are local to each unique source's point interval."""
        return self._view[.int32](2)

    def point_offsets(self) -> ImmSpan[Int64, origin_of(self)]:
        """Source boundaries counted in points, not scalar components."""
        return self._view[.int64](3)

    def face_offsets(self) -> ImmSpan[Int64, origin_of(self)]:
        """Source boundaries counted in faces."""
        return self._view[.int64](4)

    def index_offsets(self) -> ImmSpan[Int64, origin_of(self)]:
        """Source boundaries counted in face indices."""
        return self._view[.int64](5)

    def geometry_indices(self) -> ImmSpan[Int32, origin_of(self)]:
        """Map each instance path to one unique source index."""
        return self._view[.int32](6)

    def surface_indices(self) -> ImmSpan[Int32, origin_of(self)]:
        """Map each instance to its resolved normals/UV record, independently of topology.
        """
        return self._view[.int32](12)

    def transforms(self) -> ImmSpan[Float64, origin_of(self)]:
        """Packed USD row-vector world transforms, one per instance."""
        return self._view[.float64](7)

    def normals(self) -> ImmSpan[Float32, origin_of(self)]:
        """Flattened resolved XYZ normals when surface capture was requested."""
        return self._view[.float32](8)

    def uvs(self) -> ImmSpan[Float32, origin_of(self)]:
        """Flattened resolved UV pairs from the st primvar."""
        return self._view[.float32](9)

    def normal_offsets(self) -> ImmSpan[Int64, origin_of(self)]:
        """Surface record boundaries in normals, not scalar components."""
        return self._view[.int64](10)

    def uv_offsets(self) -> ImmSpan[Int64, origin_of(self)]:
        """Surface record boundaries in UV pairs, not scalar components."""
        return self._view[.int64](11)

    def normal_interpolations(self) raises UsdError -> List[String]:
        """One interpolation per surface record; empty when absent."""
        return self._names(2)

    def uv_interpolations(self) raises UsdError -> List[String]:
        """One interpolation per surface record; empty when absent."""
        return self._names(3)

    def materials(self) raises UsdError -> List[String]:
        """Bound material paths; their order defines the material index.

        Instances of a prototype share its material, under the path of the first.
        This and the other material views are empty without `include_materials`.
        """
        return self._names(4)

    def mesh_materials(self) -> ImmSpan[Int32, origin_of(self)]:
        """Material index per instance path for the whole mesh, or -1."""
        return self._view[.int32](13)

    def face_records(self) -> ImmSpan[Int32, origin_of(self)]:
        """Face material record per instance path, or -1 if the mesh has no
        material subsets and `mesh_materials` covers every face.
        """
        return self._view[.int32](14)

    def face_materials(self) -> ImmSpan[Int32, origin_of(self)]:
        """Material index or -1 for every face of each record.

        Faces outside all subsets have the material of the mesh. If subsets
        overlap, the first one counts.
        """
        return self._view[.int32](15)

    def face_material_offsets(self) -> ImmSpan[Int64, origin_of(self)]:
        """Face material record boundaries counted in faces."""
        return self._view[.int64](16)
