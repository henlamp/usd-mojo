// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
// Repeated writes of simulation state. Paths, types and layer mappings are
// resolved once; each step then authors through Sdf in one change block.
#include <pxr/usd/usdGeom/tokens.h>
#include <pxr/usd/usdGeom/xformable.h>

namespace {
// Attributes of one stage bound to the current edit target.
struct BoundAttributes {
    UsdStageRefPtr stage;
    UsdEditTarget target;
    SdfLayerHandle layer;
    SdfLayerOffset to_layer;
    std::vector<UsdPrim> prims;
    std::vector<AttributeEditOwner> attributes;
    bool bound = false, checked_default = false, checked_sampled = false;

    void add(const UsdPrim &p, const TfToken &name, const SdfValueTypeName &type,
             SdfVariability variability = SdfVariabilityVarying) {
        AttributeEditOwner edit;
        edit.scene_path = p.GetPath();
        edit.name = name;
        edit.type = type;
        edit.custom = custom_name(name);
        edit.variability = variability;
        prims.push_back(p);
        attributes.push_back(std::move(edit));
    }
    bool &checked(UsdTimeCode time) { return time.IsDefault() ? checked_default : checked_sampled; }
    // Returns whether locations were resolved anew.
    bool prepare() {
        // Cleared or reloaded layers drop specs, also those written only once.
        const bool alive =
            std::all_of(prims.begin(), prims.end(), [](const auto &p) { return bool(p); }) &&
            std::all_of(attributes.begin(), attributes.end(),
                        [](const auto &a) { return bool(a.authored); });
        if (bound && alive && layer && target == stage->GetEditTarget())
            return false;
        bound = false;
        checked_default = false;
        checked_sampled = false;
        target = stage->GetEditTarget();
        layer = editable_layer(target);
        to_layer = target.GetMapFunction().GetTimeOffset().GetInverse();
        for (size_t i = 0; i < attributes.size(); ++i) {
            prims[i] = stage->GetPrimAtPath(attributes[i].scene_path);
            require(bool(prims[i]),
                    "Prim does not exist: " + attributes[i].scene_path.GetString(), ErrorKind::NotFound);
            require(!prims[i].IsInstanceProxy() && !prims[i].IsInPrototype(),
                    "Cannot write below an instance: " + attributes[i].scene_path.GetString() +
                        "; make its ancestor not instanceable");
            attributes[i].authored = SdfAttributeSpecHandle();
            bind_attribute(attributes[i], prims[i], target, layer);
        }
        return bound = true;
    }
    // Only inside SdfChangeBlock and after prepare().
    template <class T> void write(size_t i, const T &value, UsdTimeCode time) {
        auto &edit = attributes[i];
        if (!edit.authored)
            edit.authored = ensure_attribute(edit, layer);
        if (time.IsDefault())
            layer->SetField(edit.spec_path, SdfFieldKeys->Default, value);
        else
            layer->SetTimeSample(edit.spec_path, to_layer * time.GetValue(), value);
    }
    void require_sample_time(UsdTimeCode time) const {
        if (!time.IsDefault())
            require(std::isfinite(to_layer * time.GetValue()),
                    "Edit target time mapping is not invertible");
    }
    // Comparing values would accept a hidden write that happens to repeat the
    // current value, so look at which layer the composed value comes from.
    bool effective(size_t i, UsdTimeCode time) const {
        const auto a = prims[i].GetAttribute(attributes[i].name);
        if (!a)
            return false;
        for (const auto &spec : a.GetPropertyStack(time)) {
            const bool sampled = !time.IsDefault() && (spec->HasField(SdfFieldKeys->TimeSamples) ||
                                                       spec->HasField(SdfFieldKeys->Spline));
            if (sampled || spec->HasField(SdfFieldKeys->Default))
                return spec->GetLayer() == layer && spec->GetPath() == attributes[i].spec_path;
        }
        return false;
    }
};
// An incomplete write must resolve, author and verify everything again.
template <class F> void complete_or_unbind(BoundAttributes &binding, F &&f) {
    try {
        f();
    } catch (...) {
        binding.bound = false;
        binding.checked_default = false;
        binding.checked_sampled = false;
        throw;
    }
}
std::vector<double> host_numbers(const void *data, int64_t count, size_t expected, int32_t wide,
                                 const char *what) {
    require(count >= 0 && size_t(count) == expected && (data || !count),
            std::string(what) + " extent mismatch");
    std::vector<double> result(expected);
    for (size_t i = 0; i < expected; ++i) {
        result[i] = wide ? static_cast<const double *>(data)[i]
                         : double(static_cast<const float *>(data)[i]);
        require(std::isfinite(result[i]), std::string(what) + " must be finite",
                ErrorKind::InvalidData);
    }
    return result;
}

struct ColumnWriterOwner {
    BoundAttributes binding;
    VtValue sample;
    uint64_t kind = 0, width = 0;
};
ColumnWriterOwner &column_writer(uint64_t h) {
    require(h, "Column writer is closed");
    return *reinterpret_cast<ColumnWriterOwner *>(h);
}
template <class T> bool describe_column_writer(ColumnWriterOwner &w) {
    if constexpr (!Packed<T>::numeric)
        return false;
    else {
        if (!w.sample.IsHolding<T>())
            return false;
        w.kind = component_kind<typename Packed<T>::Component>();
        w.width = Packed<T>::width;
        return true;
    }
}
template <class T>
bool write_column(ColumnWriterOwner &w, const void *data, UsdTimeCode time) {
    if constexpr (!Packed<T>::numeric)
        return false;
    else {
        if (!w.sample.IsHolding<T>())
            return false;
        using P = Packed<T>;
        const auto *in = static_cast<const typename P::Component *>(data);
        const auto rows = w.binding.attributes.size();
        if constexpr (std::is_same_v<T, bool>)
            for (size_t i = 0; i < rows; ++i)
                require(in[i] <= 1, "Boolean components must be 0 or 1");
        const bool verify = w.binding.prepare() || !w.binding.checked(time);
        w.binding.require_sample_time(time);
        if (!time.IsDefault())
            for (const auto &attr : w.binding.attributes)
                require(attr.variability != SdfVariabilityUniform,
                        "Cannot author time samples on uniform attribute <" +
                            attr.scene_path.GetString() + "." + attr.name.GetString() + ">");
        if constexpr (std::is_same_v<T, SdfTimeCode>)
            for (size_t i = 0; i < rows; ++i) {
                require(std::isfinite(in[i]), "TimeCode value must be finite",
                        ErrorKind::InvalidData);
                require(std::isfinite(w.binding.to_layer * in[i]),
                        "Edit target time mapping is not invertible");
            }
        {
            SdfChangeBlock changes;
            for (size_t i = 0; i < rows; ++i) {
                auto value = P::get(in + i * P::width);
                if constexpr (std::is_same_v<T, SdfTimeCode>)
                    value = SdfTimeCode(w.binding.to_layer * value.GetValue());
                w.binding.write(i, value, time);
            }
        }
        if (verify) {
            for (size_t i = 0; i < rows; ++i)
                require(w.binding.effective(i, time),
                        "A stronger opinion hides the value written to <" +
                            w.binding.attributes[i].scene_path.GetString() + "." +
                            w.binding.attributes[i].name.GetString() + ">");
            w.binding.checked(time) = true;
        }
        return true;
    }
}

struct PoseNode {
    SdfPath path;
    UsdPrim prim;
    int64_t parent = -1, row = -1;
};
struct PoseRow {
    // World matrix = residual * rigid pose; the residual keeps scale and shear.
    GfMatrix4d residual{1.0};
    bool has_residual = false, has_parent_op = false, reset = false;
    size_t node = 0, translate = 0, orient = 0, order = 0;
    size_t residual_op = 0, parent_op = 0;
};
struct PoseWriterOwner {
    BoundAttributes binding;
    std::vector<SdfPath> paths;
    std::vector<PoseNode> nodes;
    std::vector<PoseRow> rows;
};
PoseWriterOwner &pose_writer(uint64_t h) {
    require(h, "Pose writer is closed");
    return *reinterpret_cast<PoseWriterOwner *>(h);
}
GfMatrix4d rigid_matrix(const GfQuatd &q, const GfVec3d &t) {
    GfMatrix4d m(1.0);
    m.SetRotateOnly(q);
    m.SetTranslateOnly(t);
    return m;
}
// The same decomposition as the SDK physics parser, so its poses round-trip.
GfMatrix4d rigid_part(const GfMatrix4d &m) {
    const GfTransform t(m);
    return rigid_matrix(t.GetRotation().GetQuat().GetNormalized(), m.ExtractTranslation());
}
bool near_identity(const GfMatrix4d &m) { return GfIsClose(m, GfMatrix4d(1.0), 1e-6); }
GfMatrix4d inverse_or_raise(const GfMatrix4d &m, const SdfPath &path) {
    double determinant = 0;
    auto result = m.GetInverse(&determinant);
    require(std::isfinite(determinant) && determinant != 0,
            "Transform of <" + path.GetString() + "> is singular", ErrorKind::InvalidData);
    return result;
}
bool diagonal(const GfMatrix4d &m) {
    for (int r = 0; r < 4; ++r)
        for (int c = 0; c < 4; ++c)
            if (r != c && std::abs(m[r][c]) > 1e-12)
                return false;
    return true;
}
// Evaluate ancestors in order; written rows supply their new world matrix.
template <class F>
std::vector<GfMatrix4d> pose_worlds(const PoseWriterOwner &w, UsdTimeCode time, F &&row_world) {
    std::vector<GfMatrix4d> worlds(w.nodes.size(), GfMatrix4d(1.0));
    for (size_t i = 0; i < w.nodes.size(); ++i) {
        const auto &node = w.nodes[i];
        if (node.row >= 0) {
            worlds[i] = row_world(size_t(node.row));
            continue;
        }
        GfMatrix4d local(1.0);
        bool reset = false;
        if (auto xformable = UsdGeomXformable(node.prim))
            require(xformable.GetLocalTransformation(&local, &reset, time),
                    "Cannot evaluate transform of <" + node.prim.GetPath().GetString() + ">",
                    ErrorKind::InvalidData);
        worlds[i] = reset || node.parent < 0 ? local : local * worlds[size_t(node.parent)];
    }
    return worlds;
}
void refresh_nodes(PoseWriterOwner &w) {
    for (auto &node : w.nodes)
        if (!node.prim) {
            node.prim = w.binding.stage->GetPrimAtPath(node.path);
            require(bool(node.prim), "Prim does not exist: " + node.path.GetString(),
                    ErrorKind::NotFound);
        }
}
void author_poses(PoseWriterOwner &w, const std::vector<GfMatrix4d> &rigid, UsdTimeCode time,
                  bool first);
void write_poses(PoseWriterOwner &w, const std::vector<double> &p, const std::vector<double> &q,
                 UsdTimeCode time) {
    std::vector<GfMatrix4d> rigid(w.rows.size());
    for (size_t i = 0; i < w.rows.size(); ++i) {
        GfQuatd rotation(q[4 * i], q[4 * i + 1], q[4 * i + 2], q[4 * i + 3]);
        const auto length = rotation.GetLength();
        require(length > 1e-6, "Orientation of <" + w.paths[i].GetString() + "> is zero",
                ErrorKind::InvalidData);
        rigid[i] = rigid_matrix(rotation / length, GfVec3d(p[3 * i], p[3 * i + 1], p[3 * i + 2]));
    }
    refresh_nodes(w);
    const bool first = w.binding.prepare();
    w.binding.require_sample_time(time);
    // The new operations replace the old ones at the default time too. Without a
    // default value there, a recording would move the prims to their parents' origin.
    // Look at the target layer only, so that it stays complete without weaker layers.
    if (first && !time.IsDefault()) {
        std::vector<GfMatrix4d> before(w.rows.size());
        UsdGeomXformCache cache;
        bool missing = false;
        for (size_t i = 0; i < w.rows.size(); ++i) {
            const auto &row = w.rows[i];
            const auto &p = w.nodes[row.node].prim;
            before[i] = rigid_part(cache.GetLocalToWorldTransform(p));
            missing = missing ||
                      !w.binding.layer->HasField(
                          w.binding.attributes[row.translate].spec_path,
                          SdfFieldKeys->Default) ||
                      !w.binding.layer->HasField(
                          w.binding.attributes[row.orient].spec_path,
                          SdfFieldKeys->Default);
        }
        if (missing)
            author_poses(w, before, UsdTimeCode::Default(), true);
    }
    author_poses(w, rigid, time, first);
}
void author_poses(PoseWriterOwner &w, const std::vector<GfMatrix4d> &rigid, UsdTimeCode time,
                  bool first) {
    const auto worlds =
        pose_worlds(w, time, [&](size_t row) { return w.rows[row].residual * rigid[row]; });
    struct Local {
        GfVec3d translation;
        GfQuatd rotation;
        GfMatrix4d parent;
    };
    std::vector<Local> locals(w.rows.size());
    for (size_t i = 0; i < w.rows.size(); ++i) {
        const auto &row = w.rows[i];
        const auto parent = w.nodes[row.node].parent;
        GfMatrix4d outer(1.0);
        if (!row.reset && parent >= 0)
            outer = worlds[size_t(parent)];
        const auto outer_rigid = rigid_part(outer);
        const auto outer_residual = outer * outer_rigid.GetInverse();
        const bool rigid_parent = near_identity(outer_residual);
        require(rigid_parent || row.has_parent_op,
                "Ancestors of <" + w.paths[i].GetString() + "> became scaled after binding",
                ErrorKind::Unsupported);
        const auto local = rigid[i] * outer_rigid.GetInverse();
        locals[i] = {local.ExtractTranslation(), local.ExtractRotationQuat().GetNormalized(),
                     rigid_parent ? GfMatrix4d(1.0) : inverse_or_raise(outer_residual, w.paths[i])};
    }
    {
        SdfChangeBlock changes;
        for (size_t i = 0; i < w.rows.size(); ++i) {
            const auto &row = w.rows[i];
            w.binding.write(row.translate, locals[i].translation, time);
            w.binding.write(row.orient, locals[i].rotation, time);
            if (row.has_parent_op)
                w.binding.write(row.parent_op, locals[i].parent, time);
            if (!first)
                continue;
            // The local matrix is residual * orient * translate * inverse parent residual;
            // xformOpOrder lists the outermost operation first.
            VtTokenArray order;
            if (row.reset)
                order.push_back(UsdGeomXformOpTypes->resetXformStack);
            if (row.has_parent_op)
                order.push_back(w.binding.attributes[row.parent_op].name);
            order.push_back(w.binding.attributes[row.translate].name);
            order.push_back(w.binding.attributes[row.orient].name);
            if (row.has_residual) {
                const auto &op = w.binding.attributes[row.residual_op];
                order.push_back(op.name);
                const auto &m = row.residual;
                if (op.type == SdfValueTypeNames->Double3)
                    w.binding.write(row.residual_op, GfVec3d(m[0][0], m[1][1], m[2][2]),
                                    UsdTimeCode::Default());
                else
                    w.binding.write(row.residual_op, m, UsdTimeCode::Default());
            }
            w.binding.write(row.order, order, UsdTimeCode::Default());
        }
    }
    const bool verify = first || !w.binding.checked(time);
    if (!verify)
        return;
    UsdGeomXformCache cache(time);
    for (size_t i = 0; i < w.rows.size(); ++i) {
        const auto &row = w.rows[i];
        const auto once = UsdTimeCode::Default();
        const auto &wanted = worlds[row.node];
        const auto actual = cache.GetLocalToWorldTransform(w.nodes[row.node].prim);
        // Rotation and scale must not hide behind the size of a large translation.
        double size[2] = {1, 1};
        for (int k = 0; k < 16; ++k)
            size[k / 12] = std::max(size[k / 12], std::abs(wanted[k / 4][k % 4]));
        bool same = w.binding.effective(row.translate, time) &&
                    w.binding.effective(row.orient, time) &&
                    w.binding.effective(row.order, once) &&
                    (!row.has_residual || w.binding.effective(row.residual_op, once)) &&
                    (!row.has_parent_op || w.binding.effective(row.parent_op, time));
        for (int k = 0; k < 16; ++k)
            same = same && std::abs(wanted[k / 4][k % 4] - actual[k / 4][k % 4]) <=
                               1e-5 * size[k / 12];
        require(same, "A stronger opinion hides the pose written to <" + w.paths[i].GetString() + ">");
    }
    w.binding.checked(time) = true;
}
} // namespace

USDM_API uint64_t usdm_column_writer_open(uint64_t h, uint64_t paths, const char *name,
                                          const char *type) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<ColumnWriterOwner>();
        const auto key = attr_name(name);
        const auto t = column_type(type);
        result->sample = t.GetDefaultValue();
#define USDM_VALUE_TYPE(T, Width, Member) if (!result->width) describe_column_writer<T>(*result);
#include "value_types.inc"
#undef USDM_VALUE_TYPE
        require(result->width, std::string("Column writer needs a numeric type without array: ") + type,
                ErrorKind::Unsupported);
        result->binding.stage = owner(h).stage;
        std::set<SdfPath> seen;
        for (const auto &path : strings_owner(paths).values) {
            const auto p = prim(h, path.c_str());
            require(!p.IsPseudoRoot(), "Cannot author attribute on pseudo-root");
            require(seen.insert(p.GetPath()).second, "Repeated prim: " + path);
            result->binding.add(p, key, t);
        }
        // Report wrong prims and types now, not at the first step.
        result->binding.prepare();
        result->binding.bound = false;
        return result;
    });
}
USDM_API void usdm_column_writer_close(uint64_t h) noexcept {
    delete reinterpret_cast<ColumnWriterOwner *>(h);
}
USDM_API int32_t usdm_column_writer_write(uint64_t h, uint64_t stage, const void *data,
                                          int64_t components, uint64_t kind, double t,
                                          int32_t d) noexcept {
    return protect(
        [&] {
            auto &w = column_writer(h);
            require(w.binding.stage == owner(stage).stage, "Column writer belongs to another stage");
            require(kind == w.kind, "Component dtype differs from the USD type",
                    ErrorKind::TypeMismatch);
            require(components >= 0 && (data || !components) &&
                        uint64_t(components) == w.width * w.binding.attributes.size(),
                    "Column value extent mismatch");
            const auto time = time_code(t, d);
            complete_or_unbind(w.binding, [&] {
#define USDM_VALUE_TYPE(T, Width, Member) if (write_column<T>(w, data, time)) return;
#include "value_types.inc"
#undef USDM_VALUE_TYPE
                throw BridgeError(ErrorKind::Internal, "Unknown column writer type");
            });
            return int32_t(0);
        },
        int32_t(-1));
}
USDM_API uint64_t usdm_pose_writer_open(uint64_t h, uint64_t paths, double t, int32_t d) noexcept {
    return protect_owned([&] {
        const auto time = time_code(t, d);
        auto result = std::make_unique<PoseWriterOwner>();
        result->binding.stage = owner(h).stage;
        std::map<SdfPath, int64_t> rows;
        // SdfPath order places ancestors before descendants.
        std::map<SdfPath, size_t> nodes;
        for (const auto &path : strings_owner(paths).values) {
            const auto p = prim(h, path.c_str());
            require(bool(UsdGeomXformable(p)), "Prim is not transformable: " + path,
                    ErrorKind::TypeMismatch);
            require(rows.emplace(p.GetPath(), int64_t(rows.size())).second, "Repeated prim: " + path);
            result->paths.push_back(p.GetPath());
            for (auto item = p; item && !item.IsPseudoRoot(); item = item.GetParent())
                nodes.emplace(item.GetPath(), 0);
        }
        size_t next = 0;
        for (auto &[path, index] : nodes) {
            index = next++;
            PoseNode node;
            node.path = path;
            node.prim = result->binding.stage->GetPrimAtPath(path);
            const auto parent = nodes.find(path.GetParentPath());
            if (parent != nodes.end())
                node.parent = int64_t(parent->second);
            const auto row = rows.find(path);
            if (row != rows.end())
                node.row = row->second;
            result->nodes.push_back(node);
        }
        UsdGeomXformCache cache(time);
        for (const auto &path : result->paths) {
            PoseRow row;
            row.node = nodes.at(path);
            const auto p = result->nodes[row.node].prim;
            const auto world = cache.GetLocalToWorldTransform(p);
            row.residual = world * rigid_part(world).GetInverse();
            inverse_or_raise(row.residual, path);
            row.has_residual = !near_identity(row.residual);
            if (!row.has_residual)
                row.residual.SetIdentity();
            row.reset = UsdGeomXformable(p).GetResetXformStack();
            auto &binding = result->binding;
            const auto add = [&](const char *name, const SdfValueTypeName &type,
                                 SdfVariability variability = SdfVariabilityVarying) {
                binding.add(p, TfToken(name), type, variability);
                return binding.attributes.size() - 1;
            };
            const auto outer = row.reset ? GfMatrix4d(1.0) : cache.GetParentToWorldTransform(p);
            row.has_parent_op = !near_identity(outer * rigid_part(outer).GetInverse());
            row.translate = add("xformOp:translate:usd_mojo", SdfValueTypeNames->Double3);
            row.orient = add("xformOp:orient:usd_mojo", SdfValueTypeNames->Quatd);
            row.order = add("xformOpOrder", SdfValueTypeNames->TokenArray, SdfVariabilityUniform);
            if (row.has_residual) {
                if (diagonal(row.residual))
                    row.residual_op = add("xformOp:scale:usd_mojo", SdfValueTypeNames->Double3);
                else
                    row.residual_op = add("xformOp:transform:usd_mojo_shape", SdfValueTypeNames->Matrix4d);
            }
            if (row.has_parent_op)
                row.parent_op = add("xformOp:transform:usd_mojo_parent", SdfValueTypeNames->Matrix4d);
            result->rows.push_back(row);
        }
        result->binding.prepare();
        result->binding.bound = false;
        return result;
    });
}
USDM_API void usdm_pose_writer_close(uint64_t h) noexcept {
    delete reinterpret_cast<PoseWriterOwner *>(h);
}
USDM_API int32_t usdm_pose_writer_write(uint64_t h, uint64_t stage, const void *positions,
                                        int64_t position_count, const void *orientations,
                                        int64_t orientation_count, int32_t wide, double t,
                                        int32_t d) noexcept {
    return protect(
        [&] {
            auto &w = pose_writer(h);
            require(w.binding.stage == owner(stage).stage, "Pose writer belongs to another stage");
            const auto rows = w.rows.size();
            const auto p = host_numbers(positions, position_count, rows * 3, wide, "Position");
            const auto q = host_numbers(orientations, orientation_count, rows * 4, wide, "Orientation");
            const auto time = time_code(t, d);
            complete_or_unbind(w.binding, [&] { write_poses(w, p, q, time); });
            return int32_t(0);
        },
        int32_t(-1));
}
