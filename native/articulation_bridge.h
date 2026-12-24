// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
namespace {
struct ArticulationOwner {
    std::vector<std::string> bodies, joints, kinds;
    std::vector<int32_t> parents, parent_joints, body0, body1, axes, limit_enabled, drive_enabled,
        drive_acceleration, cone_enabled, distance_enabled;
    std::vector<float> masses, densities, centers, inertias, principal_axes, positions,
        orientations, joint_positions, joint_orientations, limits, drives, cones, linear_velocities,
        angular_velocities;
};
ArticulationOwner &articulation_owner(uint64_t h) {
    require(h, "Articulation snapshot is closed");
    return *reinterpret_cast<ArticulationOwner *>(h);
}
template <class T> T field_or(const ParsedPhysicsRecord &r, const std::string &name, T fallback) {
    auto i = r.fields.find(name);
    return i != r.fields.end() && i->second.IsHolding<T>() ? i->second.UncheckedGet<T>() : fallback;
}
void append_vec(std::vector<float> &out, const GfVec3f &v) {
    for (int i = 0; i < 3; ++i)
        out.push_back(v[i]);
}
void append_quat(std::vector<float> &out, const GfQuatf &q) {
    out.push_back(q.GetReal());
    append_vec(out, q.GetImaginary());
}
} // namespace
USDM_API uint64_t usdm_articulation_open(uint64_t h, const char *path) noexcept {
    return protect_owned([&] {
        require(path && *path, "Articulation path required");
        auto &records = parsed_physics(h).records;
        std::map<std::string, const ParsedPhysicsRecord *> bodies, joints;
        const ParsedPhysicsRecord *art = nullptr;
        for (const auto &r : records) {
            if (r.kind == "RigidBody")
                bodies.emplace(r.path, &r);
            else if (r.links.count("body0"))
                joints.emplace(r.path, &r);
            else if (r.kind == "Articulation" && r.path == path)
                art = &r;
        }
        require(art && art->valid, "Valid articulation not found", ErrorKind::NotFound);
        auto result = std::make_unique<ArticulationOwner>();
        auto &a = *result;
        const auto &body_paths = art->links.at("bodies"), &joint_paths = art->links.at("joints");
        require(!body_paths.empty() && body_paths.size() < size_t(INT32_MAX) &&
                    joint_paths.size() < size_t(INT32_MAX),
                "Invalid articulation extent", ErrorKind::InvalidData);
        std::map<std::string, int32_t> body_index, joint_index;
        const float missing = std::numeric_limits<float>::quiet_NaN();
        const GfVec3f missing_vec(missing);
        const GfQuatf missing_quat(missing, missing_vec);
        // The parser treats static colliders and disabled bodies as part of the world.
        auto is_link = [&](const SdfPath &p) {
            auto it = bodies.find(p.GetString());
            return it != bodies.end() && it->second->valid && field_or(*it->second, "enabled", true);
        };
        auto add_body = [&](const SdfPath &p) {
            auto key = p.GetString();
            if (!is_link(p) || !body_index.emplace(key, int32_t(a.bodies.size())).second)
                return;
            const auto &r = *bodies.at(key);
            a.bodies.push_back(key);
            a.masses.push_back(field_or(r, "mass", missing));
            a.densities.push_back(field_or(r, "density", missing));
            append_vec(a.centers, field_or(r, "centerOfMass", missing_vec));
            append_vec(a.inertias, field_or(r, "diagonalInertia", missing_vec));
            append_quat(a.principal_axes, field_or(r, "principalAxes", missing_quat));
            append_vec(a.positions, field_or(r, "position", missing_vec));
            append_quat(a.orientations, field_or(r, "orientation", missing_quat));
            append_vec(a.linear_velocities, field_or(r, "linearVelocity", missing_vec));
            append_vec(a.angular_velocities, field_or(r, "angularVelocity", missing_vec));
        };
        for (const auto &p : body_paths) {
            // The SDK includes an empty SdfPath for the world in fixed-base articulations.
            require(p.IsEmpty() || bodies.count(p.GetString()),
                    "Articulation body missing or invalid", ErrorKind::InvalidData);
            add_body(p);
        }
        // It lists only bodies next to another link, so a lone one is found through its
        // joint or as the root.
        auto excluded = [](const ParsedPhysicsRecord &r) {
            return field_or(r, "excludeFromArticulation", false);
        };
        for (const auto &p : joint_paths) {
            auto it = joints.find(p.GetString());
            if (it == joints.end() || !it->second->valid || excluded(*it->second))
                continue;
            for (const char *name : {"body0", "body1"})
                for (const auto &body : it->second->links.at(name))
                    add_body(body);
        }
        for (const auto &p : art->links.at("roots"))
            add_body(p);
        require(!a.bodies.empty(), "Articulation has no rigid bodies", ErrorKind::InvalidData);
        auto endpoint = [&](const ParsedPhysicsRecord &r, const char *name) {
            const auto &paths = r.links.at(name);
            if (paths.empty())
                return int32_t(-1);
            require(paths.size() == 1, "Invalid articulation joint endpoint",
                    ErrorKind::InvalidData);
            auto it = body_index.find(paths.front().GetString());
            if (it != body_index.end())
                return it->second;
            // Only an excluded joint can lead to a body of something else.
            return is_link(paths.front()) ? int32_t(-2) : int32_t(-1);
        };
        std::vector<std::vector<std::pair<int32_t, int32_t>>> edges(a.bodies.size());
        std::vector<std::pair<int32_t, int32_t>> seeds;
        for (const auto &p : joint_paths) {
            auto key = p.GetString();
            auto it = joints.find(key);
            require(it != joints.end() && it->second->valid,
                    "Articulation joint missing or invalid", ErrorKind::InvalidData);
            const auto &r = *it->second;
            int32_t j = int32_t(a.joints.size());
            require(joint_index.emplace(key, j).second, "Duplicate articulation joint",
                    ErrorKind::InvalidData);
            a.joints.push_back(key);
            a.kinds.push_back(r.kind);
            const int32_t x = endpoint(r, "body0"), y = endpoint(r, "body1");
            require(x != y || x < 0, "Invalid articulation joint endpoints",
                    ErrorKind::InvalidData);
            a.body0.push_back(x);
            a.body1.push_back(y);
            // The solver closes loops with excluded joints; they are not part of the tree.
            const bool in_tree = !excluded(r);
            if (in_tree && std::min(x, y) < 0 && std::max(x, y) >= 0)
                seeds.emplace_back(std::max(x, y), j);
            else if (in_tree && x >= 0) {
                edges[x].emplace_back(y, j);
                edges[y].emplace_back(x, j);
            }
            auto axis = field_or(r, "axis", -1);
            a.axes.push_back(axis);
            bool spherical = r.kind == "SphericalJoint";
            a.cone_enabled.push_back(spherical && field_or(r, "limit.enabled", false));
            a.cones.push_back(spherical ? field_or(r, "limit.lower", missing) : missing);
            a.cones.push_back(spherical ? field_or(r, "limit.upper", missing) : missing);
            a.distance_enabled.push_back(field_or(r, "minEnabled", false));
            a.distance_enabled.push_back(field_or(r, "maxEnabled", false));
            append_vec(a.joint_positions, field_or(r, "position0", missing_vec));
            append_vec(a.joint_positions, field_or(r, "position1", missing_vec));
            append_quat(a.joint_orientations, field_or(r, "orientation0", missing_quat));
            append_quat(a.joint_orientations, field_or(r, "orientation1", missing_quat));
            for (int dof = 0; dof < 7; ++dof) {
                std::string prefix;
                if (r.kind == "D6Joint")
                    prefix = std::string(dof_name(UsdPhysicsJointDOF(dof))) + ".";
                else if ((r.kind == "RevoluteJoint" && axis >= 0 && dof == 4 + axis) ||
                         (r.kind == "PrismaticJoint" && axis >= 0 && dof == 1 + axis) ||
                         (r.kind == "DistanceJoint" && dof == 0))
                    prefix = "";
                else
                    prefix = "unused.";
                a.limit_enabled.push_back(field_or(r, prefix + "limit.enabled", false));
                a.drive_enabled.push_back(field_or(r, prefix + "drive.enabled", false));
                a.drive_acceleration.push_back(field_or(r, prefix + "drive.acceleration", false));
                for (const char *name : {"lower", "upper"})
                    a.limits.push_back(field_or(r, prefix + "limit." + name, missing));
                for (const char *name :
                     {"targetPosition", "targetVelocity", "forceLimit", "stiffness", "damping"})
                    a.drives.push_back(field_or(r, prefix + "drive." + name, missing));
            }
        }
        for (const auto &p : art->links.at("roots")) {
            auto b = body_index.find(p.GetString());
            if (b != body_index.end()) {
                if (std::none_of(seeds.begin(), seeds.end(),
                                 [&](auto s) { return s.first == b->second; }))
                    seeds.emplace_back(b->second, -1);
            } else {
                if (bodies.count(p.GetString()))
                    continue; // A disabled root body is part of the world.
                auto j = joint_index.find(p.GetString());
                require(
                    j != joint_index.end() && (a.body0[j->second] < 0 || a.body1[j->second] < 0),
                    "SDK articulation root is not a body or world joint", ErrorKind::InvalidData);
            }
        }
        a.parents.assign(a.bodies.size(), -2);
        a.parent_joints.assign(a.bodies.size(), -1);
        std::vector<int32_t> queue;
        for (auto [body, joint] : seeds) {
            require(a.parents[body] == -2,
                    "Several joints connect <" + a.bodies[body] + "> to the world",
                    ErrorKind::InvalidData);
            a.parents[body] = -1;
            a.parent_joints[body] = joint;
            queue.push_back(body);
        }
        for (size_t i = 0; i < queue.size(); ++i) {
            int32_t body = queue[i];
            for (auto [child, joint] : edges[body]) {
                if (joint == a.parent_joints[body])
                    continue;
                require(a.parents[child] == -2,
                        "Articulation joint <" + a.joints[joint] +
                            "> closes a loop; exclude one joint of the loop with "
                            "physics:excludeFromArticulation",
                        ErrorKind::InvalidData);
                a.parents[child] = body;
                a.parent_joints[child] = joint;
                queue.push_back(child);
            }
        }
        require(queue.size() == a.bodies.size(), "Unrooted articulation body",
                ErrorKind::InvalidData);
        return result;
    });
}
USDM_API void usdm_articulation_close(uint64_t h) noexcept {
    delete reinterpret_cast<ArticulationOwner *>(h);
}
USDM_API uint64_t usdm_articulation_names(uint64_t h, int32_t kind) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<StringsOwner>();
        auto &a = articulation_owner(h);
        require(kind >= 0 && kind <= 2, "Invalid articulation selector");
        result->values = kind == 0 ? a.bodies : kind == 1 ? a.joints : a.kinds;
        return result;
    });
}
USDM_API int32_t usdm_articulation_info(uint64_t h, uint64_t *out, int64_t size) noexcept {
    return protect(
        [&] {
            auto &a = articulation_owner(h);
            write_batch_buffers(out, size, a.parents, a.parent_joints, a.body0, a.body1, a.axes,
                                a.limit_enabled, a.drive_enabled, a.drive_acceleration, a.masses,
                                a.densities, a.centers, a.inertias, a.principal_axes, a.positions,
                                a.orientations, a.joint_positions, a.joint_orientations, a.limits,
                                a.drives, a.cone_enabled, a.cones, a.distance_enabled,
                                a.linear_velocities, a.angular_velocities);
            return int32_t(0);
        },
        int32_t(-1));
}
