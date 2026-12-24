// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
#include <pxr/usd/usdGeom/primvarsAPI.h>
#include <pxr/base/gf/vec2d.h>
#include <pxr/base/gf/vec2h.h>
#include <pxr/base/gf/vec3h.h>
#include <tuple>
#include <type_traits>

namespace {
struct MeshBatchOwner {
    std::vector<std::string> paths, sources, normal_modes, uv_modes;
    std::vector<float> points, normals, uvs;
    std::vector<int32_t> counts, indices, geometry, surface_indices;
    std::vector<int64_t> point_offsets{0}, face_offsets{0}, index_offsets{0};
    std::vector<int64_t> normal_offsets{0}, uv_offsets{0};
    std::vector<double> matrices;
    // Materials per instance; face records only exist for meshes with subsets.
    std::vector<std::string> materials;
    std::vector<int32_t> mesh_materials, face_records, face_materials;
    std::vector<int64_t> face_material_offsets{0};
};
MeshBatchOwner &mesh_batch_owner(uint64_t h) {
    require(h, "Mesh batch is closed");
    return *reinterpret_cast<MeshBatchOwner *>(h);
}
struct SurfaceData {
    VtVec3fArray normals;
    VtVec2fArray uvs;
    TfToken normal_mode, uv_mode;
};
struct SurfaceRequest {
    int32_t geometry = 0;
    UsdGeomPrimvar normals, uv;
    UsdAttribute builtin_normals;
    TfToken builtin_mode;
};
// Resolve on the instance path, not its prototype: an instance can inherit a
// different constant primvar from an ancestor outside the prototype.
SurfaceRequest resolve_surface(const UsdPrim &prim, int32_t geometry) {
    UsdGeomPrimvarsAPI api(prim);
    UsdGeomMesh mesh(prim);
    SurfaceRequest result;
    result.geometry = geometry;
    result.normals = api.FindPrimvarWithInheritance(TfToken("normals"));
    if (!result.normals || !result.normals.GetAttr().HasAuthoredValueOpinion()) {
        result.normals = UsdGeomPrimvar();
        if (mesh.GetNormalsAttr().HasAuthoredValueOpinion()) {
            result.builtin_normals = mesh.GetNormalsAttr();
            result.builtin_mode = mesh.GetNormalsInterpolation();
        }
    }
    result.uv = api.FindPrimvarWithInheritance(TfToken("st"));
    if (result.uv && !result.uv.GetAttr().HasAuthoredValueOpinion())
        result.uv = UsdGeomPrimvar();
    return result;
}
SdfPath surface_attribute_key(const UsdAttribute &attr) {
    if (!attr)
        return SdfPath();
    auto prim = attr.GetPrim();
    // Attribute opinions inside a native instance are shared. Opinions on
    // different instance roots or external ancestors must stay distinct.
    if (prim.IsInstanceProxy())
        return prim.GetPrimInPrototype().GetPath().AppendProperty(attr.GetName());
    return attr.GetPath();
}
using SurfaceKey = std::tuple<int32_t, SdfPath, SdfPath>;
SurfaceKey surface_key(const SurfaceRequest &request) {
    return {request.geometry,
            surface_attribute_key(request.normals ? request.normals.GetAttr() : request.builtin_normals),
            surface_attribute_key(request.uv ? request.uv.GetAttr() : UsdAttribute())};
}
template <class Out, class In, int N>
VtArray<Out> narrow_surface(const VtArray<In> &input) {
    VtArray<Out> output;
    if constexpr (!std::is_same_v<Out, In>)
        output.resize(input.size());
    for (size_t i = 0; i < input.size(); ++i)
        for (int axis = 0; axis < N; ++axis) {
            const auto v = static_cast<double>(input[i][axis]);
            require(std::isfinite(v) && std::abs(v) <= std::numeric_limits<float>::max(),
                    "Non-finite or out-of-range surface component",
                    ErrorKind::InvalidData);
            if constexpr (!std::is_same_v<Out, In>)
                output[i][axis] = static_cast<float>(v);
        }
    if constexpr (std::is_same_v<Out, In>)
        return input;
    return output;
}
template <class Out, class Wide, class Half, int N>
VtArray<Out> surface_array(const VtValue &value) {
    if (value.IsHolding<VtArray<Out>>())
        return narrow_surface<Out, Out, N>(value.UncheckedGet<VtArray<Out>>());
    if (value.IsHolding<VtArray<Wide>>())
        return narrow_surface<Out, Wide, N>(value.UncheckedGet<VtArray<Wide>>());
    if (value.IsHolding<VtArray<Half>>())
        return narrow_surface<Out, Half, N>(value.UncheckedGet<VtArray<Half>>());
    throw BridgeError(ErrorKind::Unsupported, "Unsupported mesh surface value type");
}
bool flatten_surface(const UsdGeomPrimvar &primvar, UsdTimeCode time, VtValue &value) {
    VtValue authored;
    // A block or absent value resolves to no data at this time. Invalid
    // indices, on the other hand, must not be hidden as missing data.
    if (!primvar.GetAttr().Get(&authored, time))
        return false;
    require(primvar.GetElementSize() == 1 && primvar.ComputeFlattened(&value, time),
            "Cannot flatten mesh surface primvar", ErrorKind::InvalidData);
    return true;
}
size_t attribute_count(const MeshOwner &m, const TfToken &mode) {
    if (mode == UsdGeomTokens->constant)
        return 1;
    if (mode == UsdGeomTokens->uniform)
        return m.counts.size();
    if (mode == UsdGeomTokens->vertex || mode == UsdGeomTokens->varying)
        return m.points.size();
    if (mode == UsdGeomTokens->faceVarying)
        return m.indices.size();
    throw BridgeError(ErrorKind::Unsupported, "Unsupported mesh attribute interpolation");
}
SurfaceData capture_surface(const SurfaceRequest &request, UsdTimeCode time, const MeshOwner &m) {
    TfErrorMark diagnostics;
    SurfaceData result;
    VtValue value;
    if (request.normals) {
        if (flatten_surface(request.normals, time, value)) {
            result.normals = surface_array<GfVec3f, GfVec3d, GfVec3h, 3>(value);
            result.normal_mode = request.normals.GetInterpolation();
        }
    } else if (request.builtin_normals) {
        if (request.builtin_normals.Get(&value, time)) {
            result.normals = surface_array<GfVec3f, GfVec3d, GfVec3h, 3>(value);
            result.normal_mode = request.builtin_mode;
        }
    }
    if (request.uv) {
        if (flatten_surface(request.uv, time, value)) {
            result.uvs = surface_array<GfVec2f, GfVec2d, GfVec2h, 2>(value);
            result.uv_mode = request.uv.GetInterpolation();
        }
    }
    if (!result.normal_mode.IsEmpty())
        require(result.normals.size() == attribute_count(m, result.normal_mode),
                "Mesh normals interpolation extent mismatch", ErrorKind::InvalidData);
    if (!result.uv_mode.IsEmpty())
        require(result.uvs.size() == attribute_count(m, result.uv_mode),
                "Mesh UV interpolation extent mismatch", ErrorKind::InvalidData);
    check_diagnostics(diagnostics);
    return result;
}
// Bindings are inherited from outside an instance, so every instance is resolved
// on its own path. Equal assignments of one geometry share a face record.
void capture_materials(MeshBatchOwner &result, const std::vector<UsdPrim> &instances,
                       const std::vector<MeshOwner> &meshes, UsdTimeCode time,
                       const TfToken &purpose) {
    std::vector<UsdPrim> consumers = instances;
    std::vector<std::vector<UsdGeomSubset>> subsets(instances.size());
    for (size_t i = 0; i < instances.size(); ++i)
        for (const auto &subset :
             UsdShadeMaterialBindingAPI(instances[i]).GetMaterialBindSubsets()) {
            TfToken type;
            subset.GetElementTypeAttr().Get(&type);
            if (type != UsdGeomTokens->face)
                continue;
            subsets[i].push_back(subset);
            consumers.push_back(subset.GetPrim());
        }
    const auto bound = UsdShadeMaterialBindingAPI::ComputeBoundMaterials(consumers, purpose);
    require(bound.size() == consumers.size(), "Material count mismatch", ErrorKind::Internal);
    std::map<SdfPath, int32_t> indices;
    auto index = [&](const UsdShadeMaterial &material) {
        if (!material)
            return int32_t(-1);
        // Copies of one prototype's material count once, under the first path.
        const auto p = material.GetPrim();
        const auto source = p.IsInstanceProxy() ? p.GetPrimInPrototype() : p;
        const auto inserted = indices.emplace(source.GetPath(), int32_t(indices.size()));
        if (inserted.second)
            result.materials.push_back(material.GetPath().GetString());
        return inserted.first->second;
    };
    std::map<std::pair<int32_t, std::vector<int32_t>>, int32_t> records;
    size_t next = instances.size();
    for (size_t i = 0; i < instances.size(); ++i) {
        const auto whole = index(bound[i]);
        result.mesh_materials.push_back(whole);
        if (subsets[i].empty()) {
            result.face_records.push_back(-1);
            continue;
        }
        // The same subsets of one geometry always select the same faces.
        std::vector<int32_t> assigned{whole};
        for (size_t k = 0; k < subsets[i].size(); ++k)
            assigned.push_back(index(bound[next + k]));
        next += subsets[i].size();
        const auto key = std::make_pair(result.geometry[i], assigned);
        const auto found = records.find(key);
        if (found != records.end()) {
            result.face_records.push_back(found->second);
            continue;
        }
        const auto record = int32_t(result.face_material_offsets.size() - 1);
        records.emplace(key, record);
        result.face_records.push_back(record);
        const auto start = result.face_materials.size();
        const auto faces = meshes[result.geometry[i]].counts.size();
        result.face_materials.resize(start + faces, whole);
        std::vector<bool> taken(faces, false);
        for (size_t k = 0; k < subsets[i].size(); ++k) {
            VtIntArray selected;
            subsets[i][k].GetIndicesAttr().Get(&selected, time);
            const auto where = "Mesh subset <" + subsets[i][k].GetPath().GetString() + "> ";
            for (const int face : selected) {
                require(face >= 0 && size_t(face) < faces, where + "selects a missing face",
                        ErrorKind::InvalidData);
                // An unbound subset leaves its faces with the mesh's material.
                if (assigned[k + 1] < 0)
                    continue;
                // The first of overlapping subsets keeps the face.
                if (taken[face])
                    continue;
                taken[face] = true;
                result.face_materials[start + face] = assigned[k + 1];
            }
        }
        result.face_material_offsets.push_back(int64_t(result.face_materials.size()));
    }
}
} // namespace
USDM_API uint64_t usdm_mesh_batch_open(uint64_t h, const char *root, double t, int32_t d,
                                       int32_t proxies, int32_t parallel,
                                       int32_t surface, int32_t materials,
                                       const char *purpose) noexcept {
    return protect_owned([&] {
        require(root && *root, "Mesh batch root required");
        SdfPath path(root);
        require(path.IsAbsoluteRootOrPrimPath(), "Invalid mesh batch root");
        const TfToken binding(purpose ? purpose : "");
        require(binding == UsdShadeTokens->allPurpose || binding == UsdShadeTokens->preview ||
                    binding == UsdShadeTokens->full || binding == "physics",
                "Unknown material purpose");
        auto stage = owner(h).stage;
        auto start =
            path.IsAbsoluteRootPath() ? stage->GetPseudoRoot() : stage->GetPrimAtPath(path);
        require(bool(start), "Mesh batch root not found", ErrorKind::NotFound);
        auto time = time_code(t, d);
        UsdGeomXformCache cache(time);
        auto result = std::make_unique<MeshBatchOwner>();
        Usd_PrimFlagsPredicate predicate = UsdPrimDefaultPredicate;
        if (proxies)
            predicate = UsdTraverseInstanceProxies();
        std::map<SdfPath, int32_t> keys;
        std::vector<UsdPrim> unique, instances;
        for (const auto &p : UsdPrimRange(start, predicate)) {
            if (!UsdGeomMesh(p))
                continue;
            auto source = p.IsInstanceProxy() ? p.GetPrimInPrototype() : p;
            require(bool(source), "Mesh source missing", ErrorKind::InvalidData);
            require(unique.size() < size_t(INT32_MAX), "Too many unique meshes",
                    ErrorKind::Resource);
            auto inserted = keys.emplace(source.GetPath(), int32_t(unique.size()));
            if (inserted.second) {
                unique.push_back(source);
                result->sources.push_back(source.GetPath().GetString());
            }
            result->paths.push_back(p.GetPath().GetString());
            result->geometry.push_back(inserted.first->second);
            if (surface || materials)
                instances.push_back(p);
            const auto offset = result->matrices.size();
            result->matrices.resize(offset + 16);
            copy_matrix(result->matrices.data() + offset, cache.GetLocalToWorldTransform(p));
        }
        std::vector<MeshOwner> meshes(unique.size());
        capture_batch(unique.size(), parallel, [&](size_t i) {
            meshes[i] = capture_mesh(unique[i], time);
        });
        // Keep the first surface slot aligned with each geometry for the
        // ordinary one-surface case. Extra inherited variants never duplicate
        // point or topology storage.
        std::vector<SurfaceRequest> requests(unique.size());
        result->surface_indices = result->geometry;
        if (surface) {
            std::vector<bool> assigned(unique.size(), false);
            std::map<SurfaceKey, int32_t> surface_keys;
            for (size_t i = 0; i < instances.size(); ++i) {
                auto geometry = result->geometry[i];
                auto request = resolve_surface(instances[i], geometry);
                auto key = surface_key(request);
                auto found = surface_keys.find(key);
                if (found != surface_keys.end()) {
                    result->surface_indices[i] = found->second;
                    continue;
                }
                int32_t index = geometry;
                if (!assigned[geometry]) {
                    assigned[geometry] = true;
                    requests[geometry] = std::move(request);
                } else {
                    require(requests.size() < size_t(INT32_MAX), "Too many surface variants",
                            ErrorKind::Resource);
                    index = int32_t(requests.size());
                    requests.push_back(std::move(request));
                }
                surface_keys.emplace(std::move(key), index);
                result->surface_indices[i] = index;
            }
        }
        if (materials)
            capture_materials(*result, instances, meshes, time, binding);
        std::vector<SurfaceData> surfaces(requests.size());
        if (surface)
            capture_batch(requests.size(), parallel, [&](size_t i) {
                surfaces[i] = capture_surface(requests[i], time, meshes[requests[i].geometry]);
            });
        size_t points = 0, faces = 0, indices = 0;
        for (const auto &m : meshes) {
            require(m.points.size() <= size_t(INT64_MAX / 3) - points &&
                        m.counts.size() <= size_t(INT64_MAX) - faces &&
                        m.indices.size() <= size_t(INT64_MAX) - indices,
                    "Mesh batch extent overflow", ErrorKind::Resource);
            points += m.points.size();
            faces += m.counts.size();
            indices += m.indices.size();
        }
        result->points.reserve(points * 3);
        result->counts.reserve(faces);
        result->indices.reserve(indices);
        for (size_t i = 0; i < meshes.size(); ++i) {
            const auto &m = meshes[i];
            for (const auto &p : m.points)
                for (int axis = 0; axis < 3; ++axis)
                    result->points.push_back(p[axis]);
            result->counts.insert(result->counts.end(), m.counts.begin(), m.counts.end());
            result->indices.insert(result->indices.end(), m.indices.begin(), m.indices.end());
            result->point_offsets.push_back(int64_t(result->points.size() / 3));
            result->face_offsets.push_back(int64_t(result->counts.size()));
            result->index_offsets.push_back(int64_t(result->indices.size()));
        }
        for (const auto &s : surfaces) {
            for (const auto &n : s.normals)
                for (int axis = 0; axis < 3; ++axis)
                    result->normals.push_back(n[axis]);
            for (const auto &uv : s.uvs)
                for (int axis = 0; axis < 2; ++axis)
                    result->uvs.push_back(uv[axis]);
            result->normal_offsets.push_back(int64_t(result->normals.size() / 3));
            result->uv_offsets.push_back(int64_t(result->uvs.size() / 2));
            result->normal_modes.push_back(s.normal_mode.GetString());
            result->uv_modes.push_back(s.uv_mode.GetString());
        }
        return result;
    });
}
USDM_API void usdm_mesh_batch_close(uint64_t h) noexcept {
    delete reinterpret_cast<MeshBatchOwner *>(h);
}
USDM_API uint64_t usdm_mesh_batch_names(uint64_t h, int32_t kind) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<StringsOwner>();
        auto &b = mesh_batch_owner(h);
        require(kind >= 0 && kind <= 4, "Invalid mesh batch selector");
        result->values = kind == 0   ? b.paths
                         : kind == 1 ? b.sources
                         : kind == 2 ? b.normal_modes
                         : kind == 3 ? b.uv_modes
                                     : b.materials;
        return result;
    });
}
USDM_API int32_t usdm_mesh_batch_info(uint64_t h, uint64_t *out, int64_t size) noexcept {
    return protect(
        [&] {
            auto &b = mesh_batch_owner(h);
            write_batch_buffers(out, size, b.points, b.counts, b.indices, b.point_offsets,
                                b.face_offsets, b.index_offsets, b.geometry, b.matrices, b.normals,
                                b.uvs, b.normal_offsets, b.uv_offsets, b.surface_indices, b.mesh_materials,
                                b.face_records, b.face_materials, b.face_material_offsets);
            return int32_t(0);
        },
        int32_t(-1));
}
