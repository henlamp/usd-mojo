// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
#include <pxr/usd/usdGeom/primvarsAPI.h>
#include <pxr/base/gf/vec2d.h>
#include <pxr/base/gf/vec2h.h>
#include <pxr/base/gf/vec3h.h>
#include <type_traits>

namespace {
struct MeshBatchOwner {
    std::vector<std::string> paths, sources, normal_modes, uv_modes;
    std::vector<float> points, normals, uvs;
    std::vector<int32_t> counts, indices, geometry;
    std::vector<int64_t> point_offsets{0}, face_offsets{0}, index_offsets{0};
    std::vector<int64_t> normal_offsets{0}, uv_offsets{0};
    std::vector<double> matrices;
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
SurfaceData capture_surface(const UsdPrim &prim, UsdTimeCode time, const MeshOwner &m) {
    TfErrorMark diagnostics;
    UsdGeomMesh mesh(prim);
    UsdGeomPrimvarsAPI api(prim);
    SurfaceData result;
    VtValue value;
    auto normals = api.GetPrimvar(TfToken("normals"));
    if (normals && normals.GetAttr().HasAuthoredValueOpinion()) {
        if (flatten_surface(normals, time, value)) {
            result.normals = surface_array<GfVec3f, GfVec3d, GfVec3h, 3>(value);
            result.normal_mode = normals.GetInterpolation();
        }
    } else if (mesh.GetNormalsAttr().HasAuthoredValueOpinion()) {
        if (mesh.GetNormalsAttr().Get(&value, time)) {
            result.normals = surface_array<GfVec3f, GfVec3d, GfVec3h, 3>(value);
            result.normal_mode = mesh.GetNormalsInterpolation();
        }
    }
    auto uv = api.GetPrimvar(TfToken("st"));
    if (uv && uv.GetAttr().HasAuthoredValueOpinion()) {
        if (flatten_surface(uv, time, value)) {
            result.uvs = surface_array<GfVec2f, GfVec2d, GfVec2h, 2>(value);
            result.uv_mode = uv.GetInterpolation();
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
} // namespace
USDM_API uint64_t usdm_mesh_batch_open(uint64_t h, const char *root, double t, int32_t d,
                                       int32_t proxies, int32_t parallel,
                                       int32_t surface) noexcept {
    return protect_owned([&] {
        require(root && *root, "Mesh batch root required");
        SdfPath path(root);
        require(path.IsAbsoluteRootOrPrimPath(), "Invalid mesh batch root");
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
        std::vector<UsdPrim> unique;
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
            const auto offset = result->matrices.size();
            result->matrices.resize(offset + 16);
            copy_matrix(result->matrices.data() + offset, cache.GetLocalToWorldTransform(p));
        }
        std::vector<MeshOwner> meshes(unique.size());
        std::vector<SurfaceData> surfaces(unique.size());
        capture_batch(unique.size(), parallel, [&](size_t i) {
            meshes[i] = capture_mesh(unique[i], time);
            if (surface)
                surfaces[i] = capture_surface(unique[i], time, meshes[i]);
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
            const auto &s = surfaces[i];
            for (const auto &p : m.points)
                for (int axis = 0; axis < 3; ++axis)
                    result->points.push_back(p[axis]);
            result->counts.insert(result->counts.end(), m.counts.begin(), m.counts.end());
            result->indices.insert(result->indices.end(), m.indices.begin(), m.indices.end());
            result->point_offsets.push_back(int64_t(result->points.size() / 3));
            result->face_offsets.push_back(int64_t(result->counts.size()));
            result->index_offsets.push_back(int64_t(result->indices.size()));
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
        require(kind >= 0 && kind <= 3, "Invalid mesh batch selector");
        result->values = kind == 0   ? b.paths
                         : kind == 1 ? b.sources
                         : kind == 2 ? b.normal_modes
                                     : b.uv_modes;
        return result;
    });
}
USDM_API int32_t usdm_mesh_batch_info(uint64_t h, uint64_t *out, int64_t size) noexcept {
    return protect(
        [&] {
            auto &b = mesh_batch_owner(h);
            write_batch_buffers(out, size, b.points, b.counts, b.indices, b.point_offsets,
                                b.face_offsets, b.index_offsets, b.geometry, b.matrices, b.normals,
                                b.uvs, b.normal_offsets, b.uv_offsets);
            return int32_t(0);
        },
        int32_t(-1));
}
