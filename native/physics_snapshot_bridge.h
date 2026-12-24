// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
#include <pxr/usd/usdPhysics/parseUtils.h>
#include <pxr/usd/usdPhysics/massAPI.h>
#include <pxr/usd/usdPhysics/collisionGroup.h>
#include <pxr/usd/usdGeom/xformable.h>
#include <pxr/usd/usdPhysics/driveAPI.h>
#include <pxr/usd/usdPhysics/limitAPI.h>
#include <pxr/usd/usdPhysics/materialAPI.h>
#include <pxr/base/gf/limits.h>
#include <iterator>
#include <optional>
#include <tuple>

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
struct PhysicsIssueRecord {
    std::string path, property, severity, code, message;
    auto key() const { return std::tie(path, property, code, message); }
};
struct ParsedPhysicsOwner {
    std::vector<ParsedPhysicsRecord> records;
    std::optional<std::vector<PhysicsIssueRecord>> issues;
    std::vector<SdfPath> roots, excluded;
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
void fields(ParsedPhysicsRecord &r, const UsdPhysicsCollisionGroupDesc &d,
            const UsdStageRefPtr &stage) {
    // The SDK descriptor leaves its member uninitialized when the attribute has
    // no value, so it must not be read; the schema has no fallback either.
    bool invert = false;
    UsdPhysicsCollisionGroup(stage->GetPrimAtPath(d.primPath))
        .GetInvertFilteredGroupsAttr()
        .Get(&invert);
    r.field("invertFilteredGroups", invert);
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
// The SDK traverses every root by itself, so a nested one would be parsed twice
// unless an excluded prim lies in between.
template <class Paths> Paths distinct_roots(const Paths &include, const Paths &exclude) {
    const SdfPathSet excluded(exclude.begin(), exclude.end());
    const SdfPathSet included(include.begin(), include.end());
    SdfPathSet seen;
    Paths result;
    for (auto i = include.begin(); i != include.end(); ++i) {
        bool covered = !seen.insert(*i).second;
        for (auto path = *i; !covered && !path.IsAbsoluteRootPath() && !excluded.count(path);) {
            path = path.GetParentPath();
            covered = !excluded.count(path) && included.count(path);
        }
        if (!covered)
            result.push_back(*i);
    }
    return result;
}
// Prototypes may be overs or classes, which regular traversal leaves out.
bool regular_prim(const UsdPrim &p) { return UsdPrimDefaultPredicate(p); }
bool has_physics(const UsdPrim &root) {
    const auto filter = regular_prim(root)
                            ? UsdTraverseInstanceProxies()
                            : UsdTraverseInstanceProxies(UsdPrimIsActive && UsdPrimIsLoaded);
    for (const auto &p : UsdPrimRange(root, filter))
        if (p.HasAPI<UsdPhysicsRigidBodyAPI>() || p.HasAPI<UsdPhysicsCollisionAPI>() ||
            p.IsA<UsdPhysicsJoint>())
            return true;
    return false;
}
// The SDK parser replaces or ignores some input without a diagnostic. Compare the
// composed opinions it read at default time with what it accepts. Errors mark
// descriptors that contradict the input, warnings mark input without effect.
class PhysicsIssueScan {
  public:
    using Issues = std::vector<PhysicsIssueRecord>;
    PhysicsIssueScan(const ParsedPhysicsOwner &snapshot, const UsdStageRefPtr &stage)
        : snapshot(snapshot), records(snapshot.records), stage(stage) {}
    Issues run() const {
        std::vector<Issues> found(records.size());
        std::vector<SdfPathVector> posed(records.size());
        capture_batch(records.size(), true,
                      [&](size_t i) { check(records[i], found[i], posed[i]); });
        Issues result;
        for (auto &items : found)
            std::move(items.begin(), items.end(), std::back_inserter(result));
        check_orientations(posed, result);
        check_instancers(result);
        auto less = [](const auto &a, const auto &b) { return a.key() < b.key(); };
        std::sort(result.begin(), result.end(), less);
        // Overlapping roots and prims with several roles are visited repeatedly.
        auto same = [](const auto &a, const auto &b) { return a.key() == b.key(); };
        result.erase(std::unique(result.begin(), result.end(), same), result.end());
        return result;
    }

  private:
    static bool ends_with(const std::string &text, const std::string &suffix) {
        return text.size() >= suffix.size() &&
               text.compare(text.size() - suffix.size(), suffix.size(), suffix) == 0;
    }
    static void add(Issues &out, const UsdPrim &prim, const TfToken &property,
                    const char *severity, const char *code, std::string message) {
        out.push_back({prim.GetPath().GetString(), property.GetString(), severity, code,
                       std::move(message)});
    }
    static void add_zero(Issues &out, const UsdPrim &prim, const TfToken &property) {
        add(out, prim, property, "warning", "zero_quaternion",
            "Zero quaternion was parsed as no rotation");
    }
    template <class Q> static bool is_zero(const Q &q) {
        return q.GetLength() < GF_MIN_VECTOR_LENGTH;
    }
    // Prototypes outside of any instancer are ordinary prims for the parser.
    bool parsed_in_place(const UsdPrim &prototype, const std::set<SdfPath> &excluded) const {
        if (!regular_prim(prototype))
            return false;
        for (auto p = prototype; p; p = p.GetParent()) {
            if (p.IsA<UsdGeomPointInstancer>() || excluded.count(p.GetPath()))
                return false;
            if (std::find(snapshot.roots.begin(), snapshot.roots.end(), p.GetPath()) !=
                snapshot.roots.end())
                return true;
        }
        return false;
    }
    // The parser prunes point instancers with everything below them.
    void check_instancers(Issues &out) const {
        const std::set<SdfPath> excluded(snapshot.excluded.begin(), snapshot.excluded.end());
        for (const auto &root : snapshot.roots) {
            UsdPrimRange range(stage->GetPrimAtPath(root), UsdTraverseInstanceProxies());
            for (auto i = range.begin(); i != range.end(); ++i) {
                if (excluded.count(i->GetPath())) {
                    i.PruneChildren();
                    continue;
                }
                const auto instancer = UsdGeomPointInstancer(*i);
                if (!instancer)
                    continue;
                i.PruneChildren();
                SdfPathVector prototypes;
                instancer.GetPrototypesRel().GetForwardedTargets(&prototypes);
                for (const auto &path : prototypes) {
                    const auto prototype = stage->GetPrimAtPath(path);
                    if (!prototype || !has_physics(prototype))
                        continue;
                    if (parsed_in_place(prototype, excluded))
                        add(out, *i, UsdGeomTokens->prototypes, "error", "parsed_prototype",
                            "Prototype <" + path.GetString() +
                                "> was parsed as an object of its own; exclude it and read the "
                                "instances with InstancedPhysics");
                    else
                        add(out, *i, UsdGeomTokens->prototypes, "error", "skipped_instancer",
                            "Physics of prototype <" + path.GetString() +
                                "> was skipped; read it with InstancedPhysics");
                }
            }
        }
    }
    void check(const ParsedPhysicsRecord &r, Issues &out, SdfPathVector &posed) const {
        auto prim = stage->GetPrimAtPath(SdfPath(r.path));
        if (!prim)
            return;
        const bool joint = ends_with(r.kind, "Joint"),
                   shape = ends_with(r.kind, "Shape");
        if (joint)
            check_joint(UsdPhysicsJoint(prim), r.kind, out, posed);
        else if (shape || r.kind == "RigidBody")
            posed.push_back(prim.GetPath());
        else if (r.kind == "Scene")
            check_gravity(UsdPhysicsScene(prim), out);
        // The parser reports invalid shapes itself; they have no materials.
        if (shape && r.valid) {
            check_material(prim, r.links.at("materials"), out);
            if (r.kind == "MeshShape")
                check_subsets(prim, out);
        }
        // The parsed axis identifies exactly those kinds that have one.
        if (r.fields.count("axis"))
            check_axis(
                prim, shape ? UsdGeomTokens->axis : UsdPhysicsTokens->physicsAxis, out);
    }
    // The parser skips bindings, also inherited ones, unless the collider itself
    // has the binding API.
    static UsdPrim physics_material(const UsdPrim &prim) {
        const auto material = UsdShadeMaterialBindingAPI(prim)
                                  .ComputeBoundMaterial(TfToken("physics"))
                                  .GetPrim();
        return material && material.HasAPI<UsdPhysicsMaterialAPI>() ? material : UsdPrim();
    }
    static void add_ignored(Issues &out, const UsdPrim &prim, const UsdPrim &material) {
        add(out, prim, TfToken("apiSchemas"), "error", "ignored_material",
            "Physics material <" + material.GetPath().GetString() +
                "> was ignored because <" + prim.GetPath().GetString() +
                "> has no MaterialBindingAPI");
    }
    // The same applies to each face subset, whatever the mesh itself has.
    static void check_subsets(const UsdPrim &mesh, Issues &out) {
        const auto subsets = UsdGeomSubset::GetAllGeomSubsets(UsdGeomImageable(mesh));
        if (subsets.empty())
            return;
        const auto inherited = physics_material(mesh);
        for (const auto &subset : subsets) {
            TfToken type;
            subset.GetElementTypeAttr().Get(&type);
            const auto prim = subset.GetPrim();
            if (type != UsdGeomTokens->face || prim.HasAPI<UsdShadeMaterialBindingAPI>())
                continue;
            const auto material = physics_material(prim);
            if (material && material != inherited)
                add_ignored(out, prim, material);
        }
    }
    static void check_material(const UsdPrim &prim, const SdfPathVector &parsed, Issues &out) {
        if (prim.HasAPI<UsdShadeMaterialBindingAPI>())
            return;
        const auto material = physics_material(prim);
        if (material &&
            std::find(parsed.begin(), parsed.end(), material.GetPath()) == parsed.end())
            add_ignored(out, prim, material);
    }
    // The schema requests earth gravity with any negative value; the parser
    // recognizes only negative infinity.
    static void check_gravity(const UsdPhysicsScene &scene, Issues &out) {
        const auto attr = scene.GetGravityMagnitudeAttr();
        float value = 0;
        if (attr.Get(&value) && value < 0 && value >= -usdPhysicsSentinelLimit)
            add(out, scene.GetPrim(), attr.GetName(), "error", "negative_gravity",
                "Negative gravity requests earth gravity but was parsed literally");
    }
    static void check_axis(const UsdPrim &prim, const TfToken &name, Issues &out) {
        TfToken axis;
        prim.GetAttribute(name).Get(&axis);
        if (axis != UsdPhysicsTokens->x && axis != UsdPhysicsTokens->y &&
            axis != UsdPhysicsTokens->z)
            add(out, prim, name, "error", "unknown_axis",
                "Unknown axis '" + axis.GetString() + "' was parsed as X");
    }
    void check_joint(const UsdPhysicsJoint &joint, const std::string &kind, Issues &out,
                     SdfPathVector &posed) const {
        const auto prim = joint.GetPrim();
        for (const auto &attr : {joint.GetLocalRot0Attr(), joint.GetLocalRot1Attr()}) {
            GfQuatf rotation;
            if (attr.Get(&rotation) && is_zero(rotation))
                add_zero(out, prim, attr.GetName());
        }
        for (const auto &rel : {joint.GetBody0Rel(), joint.GetBody1Rel()})
            check_target(prim, rel, out, posed);
        if (kind == "RevoluteJoint") {
            UsdPhysicsRevoluteJoint item(prim);
            const auto low = item.GetLowerLimitAttr(), high = item.GetUpperLimitAttr();
            check_limit_pair(prim, low, bounded(low, false), high, bounded(high, true),
                             out);
        } else if (kind == "SphericalJoint") {
            UsdPhysicsSphericalJoint item(prim);
            const auto a = item.GetConeAngle0LimitAttr(),
                       b = item.GetConeAngle1LimitAttr();
            check_limit_pair(prim, a, cone_bounded(a), b, cone_bounded(b), out);
        }
        check_joint_apis(prim, kind, out);
    }
    void check_target(const UsdPrim &prim, const UsdRelationship &rel, Issues &out,
                      SdfPathVector &posed) const {
        SdfPathVector targets;
        const bool composed = rel.GetTargets(&targets);
        if (targets.empty()) {
            // An empty list means the world, unless a target failed to compose.
            if (!composed && rel.HasAuthoredTargets())
                add(out, prim, rel.GetName(), "error", "missing_joint_target",
                    "Joint target cannot be composed and was parsed as the world");
            return;
        }
        if (!composed)
            add(out, prim, rel.GetName(), "error", "missing_joint_target",
                "A joint target cannot be composed; <" + targets.front().GetString() +
                    "> was parsed instead or in addition");
        if (targets.size() > 1)
            add(out, prim, rel.GetName(), "error", "multiple_joint_targets",
                "Only the first of " + std::to_string(targets.size()) +
                    " joint targets was parsed");
        if (auto target = stage->GetPrimAtPath(targets.front()))
            posed.push_back(target.GetPath());
        else
            add(out, prim, rel.GetName(), "error", "missing_joint_target",
                "Joint target <" + targets.front().GetString() +
                    "> does not exist and was parsed as the world");
    }
    static bool bounded(const UsdAttribute &attr, bool upper) {
        float value = 0;
        return attr.Get(&value) && std::isfinite(value) &&
               (upper ? value < usdPhysicsSentinelLimit
                      : value > -usdPhysicsSentinelLimit);
    }
    static bool cone_bounded(const UsdAttribute &attr) {
        float value = -1;
        return attr.Get(&value) && std::isfinite(value) && value >= 0;
    }
    // The parser enables these limits only if both sides are bounded.
    static void check_limit_pair(const UsdPrim &prim, const UsdAttribute &a, bool has_a,
                                 const UsdAttribute &b, bool has_b, Issues &out) {
        if (has_a != has_b)
            add(out, prim, (has_a ? a : b).GetName(), "error", "one_sided_limit",
                "Limit without a bound on the other side was parsed as disabled");
    }
    static void check_joint_apis(const UsdPrim &prim, const std::string &kind,
                                 Issues &out) {
        const auto &tokens = *UsdPhysicsTokens;
        const bool generic = kind == "D6Joint";
        auto known = [&](const TfToken &name) {
            return name == tokens.distance || name == tokens.transX ||
                   name == tokens.transY || name == tokens.transZ ||
                   name == tokens.rotX || name == tokens.rotY || name == tokens.rotZ;
        };
        auto ignored = [&](const char *schema, const TfToken &name) {
            const auto applied = std::string(schema) + ":" + name.GetString();
            add(out, prim, TfToken("apiSchemas"), "warning", "ignored_joint_api",
                applied + " is not read for " + kind + " and was ignored");
        };
        for (const auto &limit : UsdPhysicsLimitAPI::GetAll(prim))
            if (!generic || !known(limit.GetName()))
                ignored("PhysicsLimitAPI", limit.GetName());
        for (const auto &drive : UsdPhysicsDriveAPI::GetAll(prim)) {
            const auto name = drive.GetName();
            if (!(generic ? known(name)
                          : (kind == "RevoluteJoint" && name == tokens.angular) ||
                                (kind == "PrismaticJoint" && name == tokens.linear))) {
                ignored("PhysicsDriveAPI", name);
                continue;
            }
            TfToken type;
            const auto attr = drive.GetTypeAttr();
            attr.Get(&type);
            if (type != tokens.force && type != tokens.acceleration)
                add(out, prim, attr.GetName(), "error", "unknown_drive_type",
                    "Unknown drive type '" + type.GetString() +
                        "' was parsed as force");
        }
    }
    static bool resets_transform(const UsdPrim &prim) {
        auto xform = UsdGeomXformable(prim);
        return xform && xform.GetResetXformStack();
    }
    // World poses depend on every ancestor up to a reset of the transform stack.
    void check_orientations(const std::vector<SdfPathVector> &posed,
                            Issues &out) const {
        SdfPathSet unique;
        for (const auto &paths : posed)
            for (auto path : paths)
                for (; path.IsPrimPath() && unique.insert(path).second;)
                    path = path.GetParentPath();
        const SdfPathVector prims(unique.begin(), unique.end());
        std::vector<Issues> found(prims.size());
        capture_batch(prims.size(), true, [&](size_t i) {
            check_orientation(stage->GetPrimAtPath(prims[i]), found[i]);
        });
        std::map<SdfPath, Issues *> zero;
        for (size_t i = 0; i < prims.size(); ++i)
            if (!found[i].empty())
                zero.emplace(prims[i], &found[i]);
        // Resets matter only for the rare case that something was found.
        SdfPathSet visited;
        if (!zero.empty())
            for (const auto &paths : posed)
                for (auto path : paths)
                    for (; path.IsPrimPath() && visited.insert(path).second;
                         path = path.GetParentPath()) {
                        auto item = zero.find(path);
                        if (item != zero.end())
                            out.insert(out.end(), item->second->begin(),
                                       item->second->end());
                        if (resets_transform(stage->GetPrimAtPath(path)))
                            break;
                    }
    }
    static void check_orientation(const UsdPrim &prim, Issues &out) {
        // Most prims have no orientation; the names are cheaper than the ops.
        VtTokenArray order;
        auto attr = prim.GetAttribute(UsdGeomTokens->xformOpOrder);
        if (!attr || !attr.Get(&order) ||
            std::none_of(order.cbegin(), order.cend(), [](const TfToken &name) {
                return name.GetString().find("xformOp:orient") != std::string::npos;
            }))
            return;
        bool reset = false;
        for (const auto &op : UsdGeomXformable(prim).GetOrderedXformOps(&reset)) {
            VtValue value;
            if (op.GetOpType() != UsdGeomXformOp::TypeOrient ||
                !op.Get(&value, UsdTimeCode::Default()))
                continue;
            if ((value.IsHolding<GfQuatd>() &&
                 is_zero(value.UncheckedGet<GfQuatd>())) ||
                (value.IsHolding<GfQuatf>() &&
                 is_zero(value.UncheckedGet<GfQuatf>())) ||
                (value.IsHolding<GfQuath>() && is_zero(value.UncheckedGet<GfQuath>())))
                add_zero(out, prim, op.GetName());
        }
    }
    const ParsedPhysicsOwner &snapshot;
    const std::vector<ParsedPhysicsRecord> &records;
    const UsdStageRefPtr &stage;
};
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
        for (const auto &path : include)
            require(bool(stage->GetPrimAtPath(path)),
                    "Physics root does not exist: " + path.GetString(), ErrorKind::NotFound);
        include = distinct_roots(include, exclude);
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
        result->roots = include;
        result->excluded = exclude;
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
USDM_API int32_t usdm_parsed_physics_check(uint64_t h, uint64_t stage) noexcept {
    return protect(
        [&] {
            auto &snapshot = parsed_physics(h);
            snapshot.issues = PhysicsIssueScan(snapshot, owner(stage).stage).run();
            return 0;
        },
        -1);
}
USDM_API uint64_t usdm_parsed_physics_issues(uint64_t h) noexcept {
    return protect_owned([&] {
        const auto &issues = parsed_physics(h).issues;
        require(issues.has_value(), "Physics snapshot was created without check_issues");
        auto result = std::make_unique<StringsOwner>();
        for (const auto &i : *issues)
            result->values.insert(result->values.end(),
                                  {i.path, i.property, i.severity, i.code, i.message});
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
        require(v != r.fields.end(),
                r.kind + " <" + r.path + "> has no physics field '" + name + "'",
                ErrorKind::NotFound);
        return domain_value(v->second);
    });
}
USDM_API uint64_t usdm_parsed_physics_links(uint64_t h, int64_t i, const char *name) noexcept {
    return protect_owned([&] {
        require(name && *name, "Link name required");
        auto &r = parsed_record(h, i);
        auto v = r.links.find(name);
        require(v != r.links.end(),
                r.kind + " <" + r.path + "> has no physics links '" + name + "'",
                ErrorKind::NotFound);
        auto result = std::make_unique<StringsOwner>();
        for (const auto &p : v->second)
            result->values.push_back(p.GetString());
        return result;
    });
}
