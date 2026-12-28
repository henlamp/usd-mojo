// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
// Physics below point instancers. The SDK parser reads the prototypes; every
// active instance then places their bodies and static shapes in the world.
#include <pxr/usd/usdGeom/pointInstancer.h>

namespace {
struct InstancedRow {
    int32_t record, instance;
    bool body;
};
struct InstancedOwner {
    UsdStageRefPtr stage;
    SdfPath path;
    std::vector<InstancedRow> rows;
    std::vector<int32_t> records, instances, dynamic;
    std::vector<int64_t> ids;
    std::vector<double> matrices, positions, orientations, scales;
    std::vector<float> linear, angular;
    // World matrix of a row = before * instance scale, rotation, translation * instancer.
    // The residual is the scale and shear of a row for an exactly normalized rotation.
    std::vector<GfMatrix4d> before, residuals;
};
InstancedOwner &instanced_owner(uint64_t h) {
    require(h, "Instanced physics is closed");
    return *reinterpret_cast<InstancedOwner *>(h);
}
GfMatrix4d instancer_world(const UsdPrim &p, UsdTimeCode time) {
    return UsdGeomXformCache(time).GetLocalToWorldTransform(p);
}
void require_plain_prototypes(const UsdPrim &root) {
    for (const auto &p : UsdPrimRange(root, UsdTraverseInstanceProxies())) {
        const auto nested = UsdGeomPointInstancer(p);
        if (!nested)
            continue;
        SdfPathVector prototypes;
        nested.GetPrototypesRel().GetForwardedTargets(&prototypes);
        for (const auto &path : prototypes) {
            const auto prototype = p.GetStage()->GetPrimAtPath(path);
            require(!prototype || !has_physics(prototype),
                    "Physics in nested point instancer <" + p.GetPath().GetString() +
                        "> is not supported",
                    ErrorKind::Unsupported);
        }
    }
}
SdfPathVector instancer_prototypes(const UsdGeomPointInstancer &instancer) {
    SdfPathVector result;
    instancer.GetPrototypesRel().GetForwardedTargets(&result);
    for (const auto &path : result)
        require(bool(instancer.GetPrim().GetStage()->GetPrimAtPath(path)),
                "Point instancer <" + instancer.GetPath().GetString() + "> has no prototype <" +
                    path.GetString() + ">",
                ErrorKind::InvalidData);
    return result;
}
UsdGeomPointInstancer require_instancer(uint64_t h, const char *path) {
    auto result = UsdGeomPointInstancer(prim(h, path));
    require(bool(result), "Expected a PointInstancer", ErrorKind::TypeMismatch);
    return result;
}
std::unique_ptr<InstancedOwner> read_instanced(const UsdGeomPointInstancer &instancer,
                                               const ParsedPhysicsOwner &physics,
                                               UsdTimeCode time) {
    auto result = std::make_unique<InstancedOwner>();
    const auto stage = instancer.GetPrim().GetStage();
    result->stage = stage;
    result->path = instancer.GetPath();
    const auto prototypes = instancer_prototypes(instancer);
    VtIntArray indices;
    require(instancer.GetProtoIndicesAttr().Get(&indices, time),
            "PointInstancer has no prototype indices", ErrorKind::InvalidData);
    VtMatrix4dArray placed;
    require(instancer.ComputeInstanceTransformsAtTime(&placed, time, time,
                                                      UsdGeomPointInstancer::ExcludeProtoXform,
                                                      UsdGeomPointInstancer::IgnoreMask) &&
                placed.size() == indices.size(),
            "Cannot compute instance transforms", ErrorKind::InvalidData);
    const auto mask = instancer.ComputeMaskAtTime(time);
    require(mask.empty() || mask.size() == indices.size(), "Invalid instance mask",
            ErrorKind::InvalidData);
    VtInt64Array ids;
    instancer.GetIdsAttr().Get(&ids, time);
    require(ids.empty() || ids.size() == indices.size(), "Invalid instance ids",
            ErrorKind::InvalidData);
    VtVec3fArray linear, angular, scales;
    instancer.GetScalesAttr().Get(&scales, time);
    require(scales.empty() || scales.size() == indices.size(), "Invalid instance scales",
            ErrorKind::InvalidData);
    instancer.GetVelocitiesAttr().Get(&linear, time);
    instancer.GetAngularVelocitiesAttr().Get(&angular, time);
    require((linear.empty() || linear.size() == indices.size()) &&
                (angular.empty() || angular.size() == indices.size()),
            "Invalid instance velocities", ErrorKind::InvalidData);

    UsdGeomXformCache cache(time);
    struct Item {
        int32_t record;
        bool body;
        GfMatrix4d before;
    };
    // Look up the prototypes above each record instead of scanning all pairs.
    std::unordered_map<SdfPath, std::vector<size_t>, SdfPath::Hash> roots;
    for (size_t k = 0; k < prototypes.size(); ++k)
        roots[prototypes[k]].push_back(k);
    std::vector<std::vector<std::pair<size_t, SdfPath>>> contained(prototypes.size());
    for (size_t r = 0; r < physics.records.size(); ++r) {
        if (!physics.records[r].valid)
            continue;
        const SdfPath path(physics.records[r].path);
        for (auto above = path; !above.IsEmpty() && !above.IsAbsoluteRootPath();
             above = above.GetParentPath()) {
            const auto found = roots.find(above);
            if (found != roots.end())
                for (const auto k : found->second)
                    contained[k].emplace_back(r, path);
        }
    }
    std::vector<std::vector<Item>> items(prototypes.size());
    for (size_t k = 0; k < prototypes.size(); ++k) {
        const auto root = stage->GetPrimAtPath(prototypes[k]);
        require(regular_prim(root) || !has_physics(root),
                "Prototype <" + prototypes[k].GetString() +
                    "> with physics is an over, a class or below one; the SDK parser needs a def",
                ErrorKind::Unsupported);
        require_plain_prototypes(root);
        const auto to_root =
            inverse_or_raise(cache.GetLocalToWorldTransform(root), prototypes[k]);
        GfMatrix4d local(1.0);
        bool reset = false;
        if (auto xformable = UsdGeomXformable(root))
            require(xformable.GetLocalTransformation(&local, &reset, time),
                    "Cannot evaluate prototype transform", ErrorKind::InvalidData);
        for (const auto &[r, path] : contained[k]) {
            const auto &record = physics.records[r];
            const bool body = record.kind == "RigidBody";
            if (!body) {
                if (!TfStringEndsWith(record.kind, "Shape"))
                    continue;
                // A shape moves with its body, unless that lies outside the prototype.
                const auto &owner = record.links.at("rigidBody");
                if (!owner.empty() && owner[0].HasPrefix(prototypes[k]))
                    continue;
            }
            const auto world = cache.GetLocalToWorldTransform(stage->GetPrimAtPath(path));
            items[k].push_back({int32_t(r), body, world * to_root * local});
        }
    }
    // Half precision quaternions are only nearly normalized, which scales the matrix.
    std::vector<GfMatrix4d> normalized(placed.begin(), placed.end());
    for (size_t i = 0; i < normalized.size(); ++i) {
        GfMatrix4d scaling(1.0);
        if (!scales.empty())
            scaling.SetScale(GfVec3d(scales[i]));
        double determinant = 0;
        auto rotation = scaling.GetInverse(&determinant) * placed[i];
        if (determinant == 0)
            continue;
        rotation.SetTranslateOnly(GfVec3d(0.0));
        rotation.Orthonormalize(false);
        normalized[i] = scaling * rotation;
        normalized[i].SetTranslateOnly(placed[i].ExtractTranslation());
    }
    const auto outer = cache.GetLocalToWorldTransform(instancer.GetPrim());
    const auto outer_rotation = rigid_part(outer).ExtractRotation();
    const float missing = std::numeric_limits<float>::quiet_NaN();
    for (size_t i = 0; i < indices.size(); ++i) {
        require(indices[i] >= 0 && size_t(indices[i]) < prototypes.size(),
                "Prototype index out of range", ErrorKind::InvalidData);
        if (!mask.empty() && !mask[i])
            continue;
        for (const auto &item : items[indices[i]]) {
            require(result->rows.size() < size_t(INT32_MAX), "Too many instanced bodies",
                    ErrorKind::Resource);
            const auto world = item.before * placed[i] * outer;
            const GfTransform parts(world);
            const auto q = parts.GetRotation().GetQuat().GetNormalized();
            const auto offset = result->matrices.size();
            result->matrices.resize(offset + 16);
            copy_matrix(result->matrices.data() + offset, world);
            const auto t = world.ExtractTranslation();
            const auto s = parts.GetScale();
            result->positions.insert(result->positions.end(), {t[0], t[1], t[2]});
            result->orientations.insert(result->orientations.end(),
                                        {q.GetReal(), q.GetImaginary()[0], q.GetImaginary()[1],
                                         q.GetImaginary()[2]});
            result->scales.insert(result->scales.end(), {s[0], s[1], s[2]});
            GfVec3f v(missing), w(missing);
            if (!linear.empty()) {
                GfVec3d local(linear[i]);
                // A body away from the instance's origin also moves when that turns.
                if (!angular.empty())
                    local += GfCross(GfVec3d(angular[i]) * (M_PI / 180.0),
                                     (item.before * placed[i]).ExtractTranslation() -
                                         placed[i].ExtractTranslation());
                v = GfVec3f(outer.TransformDir(local));
            }
            if (!angular.empty())
                w = GfVec3f(outer_rotation.TransformDir(GfVec3d(angular[i])));
            for (int axis = 0; axis < 3; ++axis) {
                result->linear.push_back(v[axis]);
                result->angular.push_back(w[axis]);
            }
            result->rows.push_back({item.record, int32_t(i), item.body});
            result->records.push_back(item.record);
            result->instances.push_back(int32_t(i));
            result->dynamic.push_back(item.body);
            result->ids.push_back(ids.empty() ? int64_t(i) : ids[i]);
            result->before.push_back(item.before);
            const auto clean = item.before * normalized[i] * outer;
            result->residuals.push_back(clean * rigid_part(clean).GetInverse());
        }
    }
    return result;
}
void write_instances(InstancedOwner &o, const std::vector<double> &p, const std::vector<double> &q,
                     UsdTimeCode time) {
    auto instancer = UsdGeomPointInstancer(o.stage->GetPrimAtPath(o.path));
    require(bool(instancer), "Point instancer does not exist: " + o.path.GetString(),
            ErrorKind::NotFound);
    VtIntArray indices;
    instancer.GetProtoIndicesAttr().Get(&indices, time);
    const auto count = indices.size();
    VtVec3fArray positions, scales;
    instancer.GetPositionsAttr().Get(&positions, time);
    instancer.GetScalesAttr().Get(&scales, time);
    VtQuatfArray rotations;
    if (instancer.UsesOrientationsf())
        instancer.GetOrientationsfAttr().Get(&rotations, time);
    else {
        VtQuathArray half;
        instancer.GetOrientationsAttr().Get(&half, time);
        rotations.reserve(half.size());
        for (const auto &item : half)
            rotations.push_back(GfQuatf(item));
    }
    if (rotations.empty())
        rotations.assign(count, GfQuatf(1.0f));
    require(positions.size() == count && rotations.size() == count &&
                (scales.empty() || scales.size() == count),
            "Point instancer arrays changed their extent", ErrorKind::InvalidData);
    const auto to_local = inverse_or_raise(instancer_world(instancer.GetPrim(), time), o.path);
    std::vector<int32_t> writer(count, -1);
    bool any_body = false;
    for (size_t i = 0; i < o.rows.size(); ++i) {
        const auto &row = o.rows[i];
        if (!row.body)
            continue;
        any_body = true;
        require(size_t(row.instance) < count, "Point instancer lost instances", ErrorKind::InvalidData);
        const auto where = "Instance " + std::to_string(row.instance) + " of <" + o.path.GetString() + "> ";
        require(writer[row.instance] < 0,
                where + "has several bodies, but stores only one pose", ErrorKind::Unsupported);
        writer[row.instance] = int32_t(i);
        GfQuatd rotation(q[4 * i], q[4 * i + 1], q[4 * i + 2], q[4 * i + 3]);
        const auto length = rotation.GetLength();
        require(length > 1e-6, where + "has a zero orientation", ErrorKind::InvalidData);
        const auto world = o.residuals[i] * rigid_matrix(rotation / length,
                                                       GfVec3d(p[3 * i], p[3 * i + 1], p[3 * i + 2]));
        GfMatrix4d scaling(1.0);
        if (!scales.empty())
            scaling.SetScale(GfVec3d(scales[row.instance]));
        const auto placed = inverse_or_raise(o.before[i] * scaling, o.path) * world * to_local;
        auto linear = placed;
        linear.SetTranslateOnly(GfVec3d(0.0));
        require(GfIsClose(linear * linear.GetTranspose(), GfMatrix4d(1.0), 1e-4) &&
                    linear.GetDeterminant() > 0,
                where + "needs shear or another scale, which writing poses does not store", ErrorKind::Unsupported);
        positions[row.instance] = GfVec3f(placed.ExtractTranslation());
        rotations[row.instance] = GfQuatf(linear.ExtractRotationQuat().GetNormalized());
    }
    if (!any_body)
        return;
    // orientationsf hides orientations at every time, so take all its values over.
    if (!instancer.UsesOrientationsf()) {
        const auto old = instancer.GetOrientationsAttr();
        std::vector<double> samples;
        old.GetTimeSamples(&samples);
        std::vector<UsdTimeCode> times(samples.begin(), samples.end());
        times.push_back(UsdTimeCode::Default());
        for (const auto &at : times) {
            VtQuathArray half;
            if (!old.Get(&half, at) || half.empty())
                continue;
            VtQuatfArray values;
            values.reserve(half.size());
            for (const auto &item : half)
                values.push_back(GfQuatf(item));
            require(instancer.CreateOrientationsfAttr().Set(values, at),
                    "Cannot author instance orientations");
        }
    }
    require(instancer.CreatePositionsAttr().Set(positions, time) &&
                instancer.CreateOrientationsfAttr().Set(rotations, time),
            "Cannot author instance poses");
    // USD would extrapolate from the old velocities instead of using the new poses.
    for (const auto &a : {instancer.GetVelocitiesAttr(), instancer.GetAccelerationsAttr(),
                          instancer.GetAngularVelocitiesAttr()}) {
        VtVec3fArray old;
        if (a.HasAuthoredValue() && a.Get(&old, time))
            require(a.Set(VtValue(SdfValueBlock()), time) && !a.Get(&old, time),
                    "Cannot remove outdated velocities <" + a.GetPath().GetString() + ">");
    }
    const auto target = o.stage->GetEditTarget();
    const auto layer = target.GetLayer();
    auto effective_attr = [&](const UsdAttribute &a) {
        const auto expected = target.MapToSpecPath(a.GetPath());
        for (const auto &spec : a.GetPropertyStack(time)) {
            const bool sampled = !time.IsDefault() && (spec->HasField(SdfFieldKeys->TimeSamples) ||
                                                       spec->HasField(SdfFieldKeys->Spline));
            if (sampled || spec->HasField(SdfFieldKeys->Default))
                return spec->GetLayer() == layer && spec->GetPath() == expected;
        }
        return false;
    };
    VtVec3fArray stored;
    VtQuatfArray turned;
    require(effective_attr(instancer.GetPositionsAttr()) &&
                effective_attr(instancer.GetOrientationsfAttr()) &&
                instancer.GetPositionsAttr().Get(&stored, time) && stored == positions &&
                instancer.GetOrientationsfAttr().Get(&turned, time) && turned == rotations &&
                instancer.UsesOrientationsf(),
            "A stronger opinion hides the poses written to <" +
                o.path.GetString() + ">");
}
} // namespace

USDM_API uint64_t usdm_instancer_prototypes(uint64_t h, const char *path) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<StringsOwner>();
        SdfPathSet seen;
        for (const auto &item : instancer_prototypes(require_instancer(h, path)))
            if (seen.insert(item).second)
                result->values.push_back(item.GetString());
        return result;
    });
}
USDM_API uint64_t usdm_instanced_open(uint64_t h, const char *path, uint64_t physics, double t,
                                      int32_t d) noexcept {
    return protect_owned([&] {
        return read_instanced(require_instancer(h, path), parsed_physics(physics),
                              time_code(t, d));
    });
}
USDM_API void usdm_instanced_close(uint64_t h) noexcept {
    delete reinterpret_cast<InstancedOwner *>(h);
}
USDM_API int32_t usdm_instanced_info(uint64_t h, uint64_t *out, int64_t size) noexcept {
    return protect(
        [&] {
            auto &o = instanced_owner(h);
            write_batch_buffers(out, size, o.records, o.instances, o.dynamic, o.ids, o.matrices,
                                o.positions, o.orientations, o.scales, o.linear, o.angular);
            return int32_t(0);
        },
        int32_t(-1));
}
USDM_API int32_t usdm_instanced_write(uint64_t h, uint64_t stage, const void *positions,
                                      int64_t position_count, const void *orientations,
                                      int64_t orientation_count, int32_t wide, double t,
                                      int32_t d) noexcept {
    return protect(
        [&] {
            auto &o = instanced_owner(h);
            require(o.stage == owner(stage).stage, "Instanced physics belongs to another stage");
            const auto rows = o.rows.size();
            const auto p = host_numbers(positions, position_count, rows * 3, wide, "Position");
            const auto q = host_numbers(orientations, orientation_count, rows * 4, wide, "Orientation");
            write_instances(o, p, q, time_code(t, d));
            return int32_t(0);
        },
        int32_t(-1));
}
