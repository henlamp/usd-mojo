// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
#include <pxr/usd/usdGeom/subset.h>
#include <pxr/usd/usdShade/material.h>
#include <pxr/usd/usdShade/nodeGraph.h>
#include <pxr/usd/usdShade/shader.h>
#include <pxr/usd/usdShade/materialBindingAPI.h>

namespace {
struct RuntimeSceneOwner {
    UsdStageRefPtr stage;
    std::vector<SdfPath> paths;
    std::vector<std::string> types;
    std::vector<std::string> geometry_sources;
    std::vector<std::vector<SdfPath>> prototype_dependencies;
    std::vector<double> matrices;
    UsdTimeCode time = UsdTimeCode::Default();
    uint64_t generation = 0;
    bool proxies = false;
};
RuntimeSceneOwner &runtime_owner(uint64_t h) {
    require(h, "Runtime scene cache is closed");
    return *reinterpret_cast<RuntimeSceneOwner *>(h);
}
void put_matrix(std::vector<double> &data, size_t index, const GfMatrix4d &matrix) {
    copy_matrix(data.data() + index * 16, matrix);
}
RuntimeSceneOwner build_runtime(const UsdStageRefPtr &stage, UsdTimeCode time, uint64_t generation,
                                bool proxies) {
    RuntimeSceneOwner result;
    result.stage = stage;
    result.time = time;
    result.generation = generation;
    result.proxies = proxies;
    UsdGeomXformCache cache(time);
    Usd_PrimFlagsPredicate predicate = UsdPrimDefaultPredicate;
    if (proxies)
        predicate = UsdTraverseInstanceProxies();
    for (const auto &p : stage->Traverse(predicate)) {
        result.paths.push_back(p.GetPath());
        result.types.push_back(p.GetTypeName().GetString());
        auto source = p.IsInstanceProxy() ? p.GetPrimInPrototype() : p;
        result.geometry_sources.push_back(UsdGeomMesh(p) && source ? source.GetPath().GetString()
                                                                   : "");
        // A world matrix depends on every prototype ancestor, not just on
        // the mesh source. Nested instances can cross prototype boundaries.
        std::vector<SdfPath> dependencies;
        for (auto ancestor = p; ancestor && !ancestor.IsPseudoRoot();
             ancestor = ancestor.GetParent()) {
            auto prototype = ancestor.IsInstanceProxy() ? ancestor.GetPrimInPrototype()
                            : ancestor.IsInstance() ? ancestor.GetPrototype() : UsdPrim();
            if (prototype)
                dependencies.push_back(prototype.GetPath());
        }
        result.prototype_dependencies.push_back(std::move(dependencies));
        result.matrices.resize(result.paths.size() * 16);
        put_matrix(result.matrices, result.paths.size() - 1, cache.GetLocalToWorldTransform(p));
    }
    return result;
}
bool under_any(SdfPath path, const std::set<SdfPath> &roots) {
    while (!path.IsEmpty()) {
        if (roots.count(path))
            return true;
        if (path.IsAbsoluteRootPath())
            break;
        path = path.GetParentPath();
    }
    return false;
}
// Any purpose counts, and a mesh also consumes the materials of its subsets.
bool uses_material(const UsdPrim &p, bool all, const std::set<SdfPath> &materials) {
    if (!UsdGeomImageable(p) && !UsdGeomSubset(p))
        return false;
    if (all)
        return true;
    for (const auto &purpose : {UsdShadeTokens->allPurpose, UsdShadeTokens->preview,
                                UsdShadeTokens->full, TfToken("physics")}) {
        const auto material = UsdShadeMaterialBindingAPI(p).ComputeBoundMaterial(purpose).GetPrim();
        // Edits below an instance are noticed at its prototype.
        if (material && (materials.count(material.GetPath()) ||
                         (material.IsInstanceProxy() &&
                          materials.count(material.GetPrimInPrototype().GetPath()))))
            return true;
    }
    if (UsdGeomMesh(p))
        for (const auto &child : p.GetFilteredChildren(UsdTraverseInstanceProxies()))
            if (UsdGeomSubset(child) && uses_material(child, false, materials))
                return true;
    return false;
}
} // namespace
USDM_API uint64_t usdm_runtime_open(uint64_t h, double t, int32_t d, int32_t proxies) noexcept {
    return protect_owned([&] {
        auto &s = owner(h);
        return std::make_unique<RuntimeSceneOwner>(
            build_runtime(s.stage, time_code(t, d), s.generation, proxies != 0));
    });
}
USDM_API void usdm_runtime_close(uint64_t h) noexcept {
    delete reinterpret_cast<RuntimeSceneOwner *>(h);
}
USDM_API int32_t usdm_runtime_info(uint64_t h, uint64_t *out, int64_t size) noexcept {
    return protect(
        [&] {
            require(out && size == 3, "Invalid runtime metadata extent");
            auto &s = runtime_owner(h);
            out[0] = s.generation;
            out[1] = s.matrices.size();
            out[2] = reinterpret_cast<uintptr_t>(s.matrices.data());
            return int32_t(0);
        },
        int32_t(-1));
}
USDM_API uint64_t usdm_runtime_names(uint64_t h, int32_t kind) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<StringsOwner>();
        auto &s = runtime_owner(h);
        require(kind >= 0 && kind <= 2, "Invalid runtime selector");
        if (kind == 0)
            for (const auto &p : s.paths)
                result->values.push_back(p.GetString());
        else
            result->values = kind == 1 ? s.types : s.geometry_sources;
        return result;
    });
}
namespace {
std::unique_ptr<StringsOwner> update_runtime(uint64_t h, uint64_t stage_handle, uint64_t changed,
                                             uint64_t resynced, uint64_t generation, bool all_dirty,
                                             double t, int32_t d) {
    auto &s = runtime_owner(h);
    auto &owner_stage = owner(stage_handle);
    require(s.stage == owner_stage.stage && generation == owner_stage.generation &&
                generation >= s.generation,
            "Stale change set or different stage");
    const auto time = time_code(t, d);
    bool rebuild = all_dirty || owner_stage.history_lost(s.generation);
    std::set<SdfPath> roots, materials;
    bool all_materials = false;
    auto classify = [&](const SdfPath &path, bool structural) {
        require(!path.IsEmpty(), "Invalid change path");
        if (structural && !path.IsPropertyPath())
            rebuild = true;
        auto root = path.GetPrimPath();
        if (path.IsAbsoluteRootPath())
            root = path;
        if (!root.IsEmpty())
            roots.insert(root);
        if (path.IsPropertyPath()) {
            auto name = path.GetName();
            if (name.find("material:binding") == 0 || name.find("collection:") == 0)
                all_materials = true;
        }
        auto p = s.stage->GetPrimAtPath(root);
        // Networks outside a material can be shared by several of them.
        bool shader = UsdShadeShader(p) || UsdShadeNodeGraph(p);
        while (p && !p.IsPseudoRoot()) {
            if (UsdShadeMaterial(p)) {
                materials.insert(p.GetPath());
                shader = false;
                break;
            }
            p = p.GetParent();
        }
        if (shader)
            all_materials = true;
    };
    // A caller's ChangeSet can request additional invalidations, but cannot
    // hide actual edits from the authoritative bounded stage history.
    if (changed)
        for (const auto &path : strings_owner(changed).values)
            classify(SdfPath(path), false);
    if (resynced)
        for (const auto &path : strings_owner(resynced).values)
            classify(SdfPath(path), true);
    if (!rebuild && generation > s.generation) {
        for (const auto &[path, stamp] : owner_stage.changed)
            if (stamp > s.generation)
                classify(path, false);
        for (const auto &[path, stamp] : owner_stage.resynced)
            if (stamp > s.generation)
                classify(path, true);
    }
    auto result = std::make_unique<StringsOwner>();
    result->values.push_back(rebuild ? "1" : "0");
    if (rebuild) {
        auto next = build_runtime(s.stage, time, generation, s.proxies);
        for (const auto &p : next.paths)
            result->values.push_back(p.GetString());
        s = std::move(next);
        return result;
    }
    if (roots.empty() && time == s.time) {
        s.generation = generation;
        return result;
    }
    UsdGeomXformCache cache(time);
    std::vector<std::pair<size_t, GfMatrix4d>> updates;
    for (size_t i = 0; i < s.paths.size(); ++i) {
        auto p = s.stage->GetPrimAtPath(s.paths[i]);
        require(bool(p), "Runtime topology changed without resync", ErrorKind::InvalidData);
        bool dirty = time != s.time || under_any(s.paths[i], roots);
        if (!dirty && !roots.empty())
            for (const auto &dependency : s.prototype_dependencies[i])
                if (under_any(dependency, roots)) {
                    dirty = true;
                    break;
                }
        if (!dirty && (all_materials || !materials.empty()))
            dirty = uses_material(p, all_materials, materials);
        if (dirty) {
            result->values.push_back(s.paths[i].GetString());
            updates.emplace_back(i, cache.GetLocalToWorldTransform(p));
        }
    }
    for (const auto &item : updates)
        put_matrix(s.matrices, item.first, item.second);
    s.generation = generation;
    s.time = time;
    return result;
}
} // namespace
USDM_API uint64_t usdm_runtime_refresh(uint64_t h, uint64_t stage_handle, uint64_t changed,
                                       uint64_t resynced, uint64_t generation, int32_t all_dirty,
                                       double t, int32_t d) noexcept {
    return protect_owned([&] {
        return update_runtime(h, stage_handle, changed, resynced, generation, all_dirty != 0, t, d);
    });
}
USDM_API uint64_t usdm_runtime_refresh_current(uint64_t h, uint64_t stage_handle, int32_t all_dirty,
                                               double t, int32_t d) noexcept {
    return protect_owned([&] {
        return update_runtime(h, stage_handle, 0, 0, owner(stage_handle).generation, all_dirty != 0,
                              t, d);
    });
}
