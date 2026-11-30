// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
#include <pxr/usd/usdPhysics/parseUtils.h>
#include <pxr/usd/usdPhysics/massAPI.h>

namespace {
struct ParsedPhysicsRecord {
    std::string path, kind;
    bool valid;
    std::map<std::string, VtValue> fields;
    std::map<std::string, SdfPathVector> links;
    template <class T> void field(const std::string &name, const T &value) {
        fields.emplace(name, VtValue(value));
    }
    void link(const std::string &name, const SdfPath &path) {
        links[name] = path.IsEmpty() ? SdfPathVector{} : SdfPathVector{path};
    }
};
struct ParsedPhysicsOwner {
    std::vector<ParsedPhysicsRecord> records;
};
ParsedPhysicsOwner &parsed_physics(uint64_t h) {
    require(h, "Physics snapshot is closed");
    return *reinterpret_cast<ParsedPhysicsOwner *>(h);
}
ParsedPhysicsRecord &parsed_record(uint64_t h, int64_t i) {
    auto &records = parsed_physics(h).records;
    require(i >= 0 && uint64_t(i) < records.size(), "Physics descriptor index out of range");
    return records[size_t(i)];
}
void shape_fields(ParsedPhysicsRecord &r, const UsdPhysicsShapeDesc &d) {
    r.link("rigidBody", d.rigidBody);
    r.field("position", d.localPos);
    r.field("orientation", d.localRot);
    r.field("scale", d.localScale);
    r.field("enabled", d.collisionEnabled);
    r.links["materials"] = d.materials;
    r.links["owners"] = d.simulationOwners;
    r.links["filteredCollisions"] = d.filteredCollisions;
    r.links["collisionGroups"] = d.collisionGroups;
}
void joint_fields(ParsedPhysicsRecord &r, const UsdPhysicsJointDesc &d) {
    r.link("rel0", d.rel0);
    r.link("rel1", d.rel1);
    r.link("body0", d.body0);
    r.link("body1", d.body1);
    r.field("position0", d.localPose0Position);
    r.field("orientation0", d.localPose0Orientation);
    r.field("position1", d.localPose1Position);
    r.field("orientation1", d.localPose1Orientation);
    r.field("enabled", d.jointEnabled);
    r.field("collisionEnabled", d.collisionEnabled);
    r.field("breakForce", d.breakForce);
    r.field("breakTorque", d.breakTorque);
    r.field("excludeFromArticulation", d.excludeFromArticulation);
}
void limit_fields(ParsedPhysicsRecord &r, const std::string &p, const UsdPhysicsJointLimit &d) {
    r.field(p + "enabled", d.enabled);
    r.field(p + "lower", d.lower);
    r.field(p + "upper", d.upper);
}
void drive_fields(ParsedPhysicsRecord &r, const std::string &p, const UsdPhysicsJointDrive &d) {
    r.field(p + "enabled", d.enabled);
    r.field(p + "targetPosition", d.targetPosition);
    r.field(p + "targetVelocity", d.targetVelocity);
    r.field(p + "forceLimit", d.forceLimit);
    r.field(p + "stiffness", d.stiffness);
    r.field(p + "damping", d.damping);
    r.field(p + "acceleration", d.acceleration);
}
const char *dof_name(UsdPhysicsJointDOF dof) {
    constexpr const char *names[] = {"distance", "transX", "transY", "transZ",
                                     "rotX",     "rotY",   "rotZ"};
    auto i = int(dof);
    require(i >= 0 && i < 7, "Unknown SDK joint axis", ErrorKind::Unsupported);
    return names[i];
}
template <class T> void fields(ParsedPhysicsRecord &, const T &, const UsdStageRefPtr &) {}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsSceneDesc &d, const UsdStageRefPtr &) {
    r.field("gravityDirection", d.gravityDirection);
    r.field("gravityMagnitude", d.gravityMagnitude);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsRigidBodyDesc &d, const UsdStageRefPtr &stage) {
    r.field("position", d.position);
    r.field("orientation", d.rotation);
    r.field("scale", d.scale);
    r.field("enabled", d.rigidBodyEnabled);
    r.field("kinematic", d.kinematicBody);
    r.field("startsAsleep", d.startsAsleep);
    r.field("linearVelocity", d.linearVelocity);
    r.field("angularVelocity", d.angularVelocity);
    r.links["collisions"] = d.collisions;
    r.links["filteredCollisions"] = d.filteredCollisions;
    r.links["owners"] = d.simulationOwners;
    auto prim = stage->GetPrimAtPath(d.primPath);
    bool mass = prim && prim.HasAPI<UsdPhysicsMassAPI>();
    r.field("hasMassAPI", mass);
    if (mass)
        for (const char *name :
             {"mass", "density", "centerOfMass", "diagonalInertia", "principalAxes"}) {
            VtValue value;
            if (prim.GetAttribute(TfToken(std::string("physics:") + name)).Get(&value))
                r.fields.emplace(name, std::move(value));
        }
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsRigidBodyMaterialDesc &d,
            const UsdStageRefPtr &) {
    r.field("staticFriction", d.staticFriction);
    r.field("dynamicFriction", d.dynamicFriction);
    r.field("restitution", d.restitution);
    r.field("density", d.density);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsArticulationDesc &d, const UsdStageRefPtr &) {
    r.links["roots"] = d.rootPrims;
    r.links["bodies"] = d.articulatedBodies;
    r.links["joints"] = d.articulatedJoints;
    r.links["filteredCollisions"] = d.filteredCollisions;
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsCollisionGroupDesc &d, const UsdStageRefPtr &) {
    r.field("invertFilteredGroups", d.invertFilteredGroups);
    r.field("mergeGroupName", d.mergeGroupName);
    r.links["filteredGroups"] = d.filteredGroups;
    r.links["mergedGroups"] = d.mergedGroups;
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsSphereShapeDesc &d, const UsdStageRefPtr &) {
    r.field("radius", d.radius);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsCubeShapeDesc &d, const UsdStageRefPtr &) {
    r.field("halfExtents", d.halfExtents);
}
template <class T> void axial_shape(ParsedPhysicsRecord &r, const T &d) {
    r.field("radius", d.radius);
    r.field("halfHeight", d.halfHeight);
    r.field("axis", int(d.axis));
}
template <class T> void asymmetric_shape(ParsedPhysicsRecord &r, const T &d) {
    r.field("topRadius", d.topRadius);
    r.field("bottomRadius", d.bottomRadius);
    r.field("halfHeight", d.halfHeight);
    r.field("axis", int(d.axis));
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsCapsuleShapeDesc &d, const UsdStageRefPtr &) {
    axial_shape(r, d);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsCylinderShapeDesc &d, const UsdStageRefPtr &) {
    axial_shape(r, d);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsConeShapeDesc &d, const UsdStageRefPtr &) {
    axial_shape(r, d);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsCapsule1ShapeDesc &d, const UsdStageRefPtr &) {
    asymmetric_shape(r, d);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsCylinder1ShapeDesc &d, const UsdStageRefPtr &) {
    asymmetric_shape(r, d);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsPlaneShapeDesc &d, const UsdStageRefPtr &) {
    r.field("axis", int(d.axis));
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsCustomShapeDesc &d, const UsdStageRefPtr &) {
    r.field("geometryToken", d.customGeometryToken);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsMeshShapeDesc &d, const UsdStageRefPtr &) {
    r.field("approximation", d.approximation);
    r.field("meshScale", d.meshScale);
    r.field("doubleSided", d.doubleSided);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsSpherePointsShapeDesc &d,
            const UsdStageRefPtr &) {
    VtVec3fArray centers;
    VtFloatArray radii;
    for (const auto &s : d.spherePoints) {
        centers.push_back(s.center);
        radii.push_back(s.radius);
    }
    r.field("centers", centers);
    r.field("radii", radii);
}
template <class T> void axial_joint(ParsedPhysicsRecord &r, const T &d) {
    r.field("axis", int(d.axis));
    limit_fields(r, "limit.", d.limit);
    drive_fields(r, "drive.", d.drive);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsRevoluteJointDesc &d, const UsdStageRefPtr &) {
    axial_joint(r, d);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsPrismaticJointDesc &d, const UsdStageRefPtr &) {
    axial_joint(r, d);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsSphericalJointDesc &d, const UsdStageRefPtr &) {
    r.field("axis", int(d.axis));
    limit_fields(r, "limit.", d.limit);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsDistanceJointDesc &d, const UsdStageRefPtr &) {
    r.field("minEnabled", d.minEnabled);
    r.field("maxEnabled", d.maxEnabled);
    limit_fields(r, "limit.", d.limit);
}
void fields(ParsedPhysicsRecord &r, const UsdPhysicsD6JointDesc &d, const UsdStageRefPtr &) {
    for (const auto &item : d.jointLimits)
        limit_fields(r, std::string(dof_name(item.first)) + ".limit.", item.second);
    for (const auto &item : d.jointDrives)
        drive_fields(r, std::string(dof_name(item.first)) + ".drive.", item.second);
}
template <class T>
void append_records(ParsedPhysicsOwner &o, const char *kind, TfSpan<const SdfPath> paths,
                    TfSpan<const UsdPhysicsObjectDesc> descriptions, const UsdStageRefPtr &stage) {
    // The SDK callback supplies contiguous descriptors of the reported concrete type.
    const auto *data = static_cast<const T *>(descriptions.data());
    for (size_t i = 0; i < paths.size(); ++i) {
        const auto &d = data[i];
        ParsedPhysicsRecord r{paths[i].GetString(), kind, d.isValid, {}, {}};
        if (d.isValid) {
            if constexpr (std::is_base_of_v<UsdPhysicsShapeDesc, T>)
                shape_fields(r, d);
            if constexpr (std::is_base_of_v<UsdPhysicsJointDesc, T>)
                joint_fields(r, d);
            fields(r, d, stage);
        }
        o.records.push_back(std::move(r));
    }
}
SdfPathVector physics_paths(uint64_t h) {
    SdfPathVector result;
    for (const auto &name : strings_owner(h).values) {
        SdfPath p(name);
        require(p.IsAbsoluteRootOrPrimPath(), "Invalid physics traversal root");
        result.push_back(p);
    }
    return result;
}
} // namespace
USDM_API uint64_t usdm_parsed_physics_open(uint64_t h, uint64_t roots, uint64_t excludes) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<ParsedPhysicsOwner>();
        auto stage = owner(h).stage;
        auto include = physics_paths(roots);
        auto exclude = physics_paths(excludes);
        require(!include.empty(), "Physics traversal requires roots");
        auto report = [&](UsdPhysicsObjectType type, TfSpan<const SdfPath> paths,
                          TfSpan<const UsdPhysicsObjectDesc> desc, const VtValue &) {
            require(paths.size() == desc.size(), "SDK physics descriptor count mismatch",
                    ErrorKind::Internal);
            if (paths.empty())
                return;
            switch (type) {
#define USDM_DESC(Name)                                                                            \
    case UsdPhysicsObjectType::Name:                                                               \
        append_records<UsdPhysics##Name##Desc>(*result, #Name, paths, desc, stage);                \
        break;
                USDM_DESC(Scene)
                USDM_DESC(RigidBody) USDM_DESC(RigidBodyMaterial) USDM_DESC(Articulation)
                    USDM_DESC(CollisionGroup) USDM_DESC(SphereShape) USDM_DESC(CubeShape)
                        USDM_DESC(CapsuleShape) USDM_DESC(Capsule1Shape) USDM_DESC(CylinderShape)
                            USDM_DESC(Cylinder1Shape) USDM_DESC(ConeShape) USDM_DESC(PlaneShape)
                                USDM_DESC(MeshShape) USDM_DESC(SpherePointsShape)
                                    USDM_DESC(CustomShape) USDM_DESC(FixedJoint)
                                        USDM_DESC(RevoluteJoint) USDM_DESC(PrismaticJoint)
                                            USDM_DESC(SphericalJoint) USDM_DESC(DistanceJoint)
                                                USDM_DESC(D6Joint) USDM_DESC(CustomJoint)
#undef USDM_DESC
                                                    default
                    : throw BridgeError(ErrorKind::Unsupported, "Unknown SDK physics descriptor");
            }
        };
        require(UsdPhysicsLoadStageFromPrimRange(stage, include, report, VtValue(),
                                                 exclude.empty() ? nullptr : &exclude),
                "USD physics parsing failed", ErrorKind::Sdk);
        std::sort(result->records.begin(), result->records.end(), [](const auto &a, const auto &b) {
            return std::tie(a.path, a.kind) < std::tie(b.path, b.kind);
        });
        return result;
    });
}
USDM_API void usdm_parsed_physics_close(uint64_t h) noexcept {
    delete reinterpret_cast<ParsedPhysicsOwner *>(h);
}
USDM_API uint64_t usdm_parsed_physics_descriptors(uint64_t h) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<StringsOwner>();
        for (const auto &r : parsed_physics(h).records)
            result->values.insert(result->values.end(), {r.path, r.kind, r.valid ? "1" : "0"});
        return result;
    });
}
USDM_API uint64_t usdm_parsed_physics_names(uint64_t h, int64_t i, int32_t links) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<StringsOwner>();
        auto &r = parsed_record(h, i);
        if (links)
            for (const auto &v : r.links)
                result->values.push_back(v.first);
        else
            for (const auto &v : r.fields)
                result->values.push_back(v.first);
        return result;
    });
}
USDM_API uint64_t usdm_parsed_physics_value(uint64_t h, int64_t i, const char *name) noexcept {
    return protect_owned([&] {
        require(name && *name, "Field name required");
        auto &r = parsed_record(h, i);
        auto v = r.fields.find(name);
        require(v != r.fields.end(), "Physics field not found", ErrorKind::NotFound);
        return domain_value(v->second);
    });
}
USDM_API uint64_t usdm_parsed_physics_links(uint64_t h, int64_t i, const char *name) noexcept {
    return protect_owned([&] {
        require(name && *name, "Link name required");
        auto &r = parsed_record(h, i);
        auto v = r.links.find(name);
        require(v != r.links.end(), "Physics links not found", ErrorKind::NotFound);
        auto result = std::make_unique<StringsOwner>();
        for (const auto &p : v->second)
            result->values.push_back(p.GetString());
        return result;
    });
}
