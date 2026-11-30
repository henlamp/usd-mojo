// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
#include <opensubdiv/far/topologyDescriptor.h>
#include <opensubdiv/far/primvarRefiner.h>

namespace {
struct SubdivisionPoint {
    GfVec3f value;
    void Clear() { value = GfVec3f(0); }
    void AddWithWeight(const SubdivisionPoint &point, float weight) {
        value += point.value * weight;
    }
};
} // namespace
USDM_API uint64_t usdm_mesh_bake(uint64_t h, const char *path, double t, int32_t d,
                                 int32_t level) noexcept {
    return protect_owned([&] {
        namespace Far = OpenSubdiv::Far;
        namespace Sdc = OpenSubdiv::Sdc;
        require(level >= 1 && level <= 6, "Subdivision level must be 1..6");
        require(path && *path, "Mesh path required");
        auto prim = owner(h).stage->GetPrimAtPath(SdfPath(path));
        require(bool(prim), "Mesh prim not found", ErrorKind::NotFound);
        UsdGeomMesh mesh(prim);
        auto time = time_code(t, d);
        auto base = capture_mesh(prim, time);
        auto scheme = read<TfToken>(mesh.GetSubdivisionSchemeAttr(), time);
        Sdc::SchemeType type;
        if (scheme == UsdGeomTokens->catmullClark)
            type = Sdc::SCHEME_CATMARK;
        else if (scheme == UsdGeomTokens->loop)
            type = Sdc::SCHEME_LOOP;
        else if (scheme == UsdGeomTokens->bilinear)
            type = Sdc::SCHEME_BILINEAR;
        else
            throw BridgeError(ErrorKind::Unsupported,
                              "Expected a subdivision mesh (Catmull-Clark, Loop or bilinear)");
        int64_t face_bound = 0;
        for (int n : base.counts) {
            require(n >= 3 && (type != Sdc::SCHEME_LOOP || n == 3),
                    "Invalid subdivision face degree", ErrorKind::InvalidData);
            face_bound += type == Sdc::SCHEME_LOOP ? 4 : n;
        }
        require(!base.counts.empty() && base.points.size() <= 2000000 &&
                    face_bound <= 2000000 / (int64_t(1) << (2 * (level - 1))),
                "Subdivision exceeds face/vertex budget", ErrorKind::Resource);
        auto holes = read<VtIntArray>(mesh.GetHoleIndicesAttr(), time);
        auto corners = read<VtIntArray>(mesh.GetCornerIndicesAttr(), time);
        auto corner_weights = read<VtFloatArray>(mesh.GetCornerSharpnessesAttr(), time);
        auto crease_indices = read<VtIntArray>(mesh.GetCreaseIndicesAttr(), time);
        auto crease_lengths = read<VtIntArray>(mesh.GetCreaseLengthsAttr(), time);
        auto crease_weights = read<VtFloatArray>(mesh.GetCreaseSharpnessesAttr(), time);
        require(corners.size() == corner_weights.size(), "Mismatched corner data",
                ErrorKind::InvalidData);
        for (int i : holes)
            require(i >= 0 && size_t(i) < base.counts.size(), "Invalid hole index",
                    ErrorKind::InvalidData);
        for (int i : corners)
            require(i >= 0 && size_t(i) < base.points.size(), "Invalid corner index",
                    ErrorKind::InvalidData);
        for (float w : corner_weights)
            require(!std::isnan(w) && w >= 0, "Invalid corner sharpness", ErrorKind::InvalidData);
        size_t total = 0, edges = 0;
        for (int len : crease_lengths) {
            require(len >= 2 && size_t(len) <= crease_indices.size() - total,
                    "Invalid crease chain", ErrorKind::InvalidData);
            total += size_t(len);
            edges += size_t(len - 1);
        }
        require(total == crease_indices.size() && (crease_weights.size() == crease_lengths.size() ||
                                                   crease_weights.size() == edges),
                "Mismatched crease data", ErrorKind::InvalidData);
        for (int i : crease_indices)
            require(i >= 0 && size_t(i) < base.points.size(), "Invalid crease index",
                    ErrorKind::InvalidData);
        for (float w : crease_weights)
            require(!std::isnan(w) && w >= 0, "Invalid crease sharpness", ErrorKind::InvalidData);
        std::vector<int> pairs;
        std::vector<float> weights;
        size_t offset = 0, edge = 0;
        for (size_t i = 0; i < crease_lengths.size(); ++i) {
            for (int j = 1; j < crease_lengths[i]; ++j) {
                pairs.push_back(crease_indices[offset + j - 1]);
                pairs.push_back(crease_indices[offset + j]);
                weights.push_back(
                    crease_weights[crease_weights.size() == crease_lengths.size() ? i : edge]);
                ++edge;
            }
            offset += size_t(crease_lengths[i]);
        }
        Far::TopologyDescriptor desc;
        desc.numVertices = int(base.points.size());
        desc.numFaces = int(base.counts.size());
        desc.numVertsPerFace = base.counts.cdata();
        desc.vertIndicesPerFace = base.indices.cdata();
        desc.isLeftHanded =
            read<TfToken>(mesh.GetOrientationAttr(), time) == UsdGeomTokens->leftHanded;
        desc.numCreases = int(weights.size());
        desc.creaseVertexIndexPairs = pairs.data();
        desc.creaseWeights = weights.data();
        desc.numCorners = int(corners.size());
        desc.cornerVertexIndices = corners.cdata();
        desc.cornerWeights = corner_weights.cdata();
        desc.numHoles = int(holes.size());
        desc.holeIndices = holes.cdata();
        Sdc::Options options;
        auto boundary = read<TfToken>(mesh.GetInterpolateBoundaryAttr(), time);
        if (boundary == UsdGeomTokens->edgeOnly)
            options.SetVtxBoundaryInterpolation(Sdc::Options::VTX_BOUNDARY_EDGE_ONLY);
        else if (boundary == UsdGeomTokens->edgeAndCorner)
            options.SetVtxBoundaryInterpolation(Sdc::Options::VTX_BOUNDARY_EDGE_AND_CORNER);
        else
            require(boundary == UsdGeomTokens->none, "Unknown subdivision boundary rule",
                    ErrorKind::Unsupported);
        if (read<TfToken>(mesh.GetTriangleSubdivisionRuleAttr(), time) == UsdGeomTokens->smooth)
            options.SetTriangleSubdivision(Sdc::Options::TRI_SUB_SMOOTH);
        using Factory = Far::TopologyRefinerFactory<Far::TopologyDescriptor>;
        Factory::Options config(type, options);
        config.validateFullTopology = true;
        std::unique_ptr<Far::TopologyRefiner> refiner(Factory::Create(desc, config));
        require(bool(refiner), "OpenSubdiv rejected topology", ErrorKind::InvalidData);
        Far::TopologyRefiner::UniformOptions uniform(level);
        uniform.fullTopologyInLastLevel = true;
        refiner->RefineUniform(uniform);
        Far::PrimvarRefiner interpolate(*refiner);
        std::vector<SubdivisionPoint> current(base.points.size());
        for (size_t i = 0; i < current.size(); ++i)
            current[i].value = base.points[i];
        for (int l = 1; l <= level; ++l) {
            std::vector<SubdivisionPoint> next(refiner->GetLevel(l).GetNumVertices());
            interpolate.Interpolate(l, current, next);
            current = std::move(next);
        }
        auto result = std::make_unique<MeshOwner>();
        result->points.resize(current.size());
        for (size_t i = 0; i < current.size(); ++i)
            result->points[i] = current[i].value;
        const auto &last = refiner->GetLevel(level);
        for (int f = 0; f < last.GetNumFaces(); ++f) {
            if (last.IsFaceHole(f))
                continue;
            auto vertices = last.GetFaceVertices(f);
            require(vertices.size() == 3 || vertices.size() == 4, "Unexpected refined face degree",
                    ErrorKind::Internal);
            result->counts.push_back(3);
            for (int i : {0, 1, 2})
                result->indices.push_back(vertices[i]);
            if (vertices.size() == 4) {
                result->counts.push_back(3);
                for (int i : {0, 2, 3})
                    result->indices.push_back(vertices[i]);
            }
        }
        validate_topology(*result);
        return result;
    });
}
