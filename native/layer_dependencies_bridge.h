// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
#include <pxr/base/tf/pathUtils.h>
#include <pxr/usd/ar/packageUtils.h>
#include <pxr/usd/ar/resolver.h>
#include <pxr/usd/ar/resolverContextBinder.h>
#include <pxr/usd/sdf/layerUtils.h>
#include <pxr/usd/sdf/variableExpression.h>
#include <pxr/usd/usd/tokens.h>
#include <pxr/usd/usdShade/udimUtils.h>
#include <array>

namespace {
// Direct dependencies of one layer. UsdUtilsExtractExternalReferences merges
// assets with references, keeps deleted list items and drops paths whose
// expressions fail, so authored fields are visited here instead.
class LayerDependencyScan {
  public:
    explicit LayerDependencyScan(const SdfLayerRefPtr &layer)
        : layer(layer), variables(layer->GetExpressionVariables()) {}
    // Kind, authored path, anchored identifier, resolved path.
    std::set<std::array<std::string, 4>> run() {
        layer->Traverse(SdfPath::AbsoluteRootPath(), [&](const SdfPath &path) {
            for (const auto &field : layer->ListFields(path))
                visit_field(path, field);
        });
        return std::move(found);
    }

  private:
    void visit_field(const SdfPath &path, const TfToken &field) {
        if (field == SdfFieldKeys->Default || field == SdfFieldKeys->TimeSamples) {
            // Check the type first: this must not load numeric arrays.
            const auto type = layer->GetFieldAs<TfToken>(path, SdfFieldKeys->TypeName);
            if (type != SdfValueTypeNames->Asset.GetAsToken() &&
                type != SdfValueTypeNames->AssetArray.GetAsToken())
                return;
        }
        if (field == SdfFieldKeys->TimeSamples) {
            for (double time : layer->ListTimeSamplesForPath(path)) {
                VtValue value;
                if (layer->QueryTimeSample(path, time, &value))
                    visit_value(value, "");
            }
            return;
        }
        const auto value = layer->GetField(path, field);
        if (field == SdfFieldKeys->SubLayers &&
            value.IsHolding<std::vector<std::string>>()) {
            for (const auto &item : value.UncheckedGet<std::vector<std::string>>())
                add("sublayer", item);
        } else if (value.IsHolding<SdfReferenceListOp>()) {
            for (const auto &item :
                 value.UncheckedGet<SdfReferenceListOp>().GetAppliedItems())
                add("reference", item.GetAssetPath());
        } else if (value.IsHolding<SdfPayloadListOp>()) {
            for (const auto &item :
                 value.UncheckedGet<SdfPayloadListOp>().GetAppliedItems())
                add("payload", item.GetAssetPath());
        } else if (field == UsdTokens->clips && value.IsHolding<VtDictionary>()) {
            for (const auto &set : value.UncheckedGet<VtDictionary>()) {
                visit_value(set.second, "");
                if (!set.second.IsHolding<VtDictionary>())
                    continue;
                const auto &clips = set.second.UncheckedGet<VtDictionary>();
                auto item = clips.find("templateAssetPath");
                if (item != clips.end() && item->second.IsHolding<std::string>())
                    add("clip_template", item->second.UncheckedGet<std::string>());
            }
        } else
            visit_value(value, field.GetString());
    }
    void visit_value(const VtValue &value, const std::string &key) {
        // An asset's own identifier is not a dependency; UsdUtils agrees.
        if (key == "assetInfo:identifier")
            return;
        if (value.IsHolding<SdfAssetPath>())
            add("asset", value.UncheckedGet<SdfAssetPath>().GetAssetPath());
        else if (value.IsHolding<VtArray<SdfAssetPath>>()) {
            for (const auto &item : value.UncheckedGet<VtArray<SdfAssetPath>>())
                add("asset", item.GetAssetPath());
        } else if (value.IsHolding<VtDictionary>())
            for (const auto &item : value.UncheckedGet<VtDictionary>())
                visit_value(item.second, key + ":" + item.first);
    }
    std::string anchored_template(const std::string &path) const {
        const auto folder = TfGetPathName(path);
        auto anchored =
            SdfComputeAssetPathRelativeToLayer(layer, folder.empty() ? "./" : folder);
        if (anchored.empty() || ArIsPackageRelativePath(anchored))
            return path;
        if (anchored.back() != '/')
            anchored += '/';
        return anchored + TfGetBaseName(path);
    }
    std::string anchored_udim(const std::string &path) const {
        const std::string pattern = "<UDIM>";
        const auto tiles = UsdShadeUdimUtils::ResolveUdimTilePaths(path, layer);
        const auto at = path.rfind(pattern);
        if (tiles.empty() || at == std::string::npos)
            return path;
        const auto &tile = tiles.front().second;
        const auto rest = path.size() - at - pattern.size();
        auto anchored = SdfComputeAssetPathRelativeToLayer(
            layer, UsdShadeUdimUtils::ReplaceUdimPattern(path, tile));
        if (anchored.size() < rest + tile.size())
            return path;
        return anchored.replace(anchored.size() - rest - tile.size(), tile.size(), pattern);
    }
    void add(const char *kind, const std::string &authored) {
        // An empty path refers to this layer.
        if (authored.empty())
            return;
        std::string path = authored, identifier, resolved;
        if (SdfVariableExpression::IsExpression(authored)) {
            auto value =
                SdfVariableExpression(authored).EvaluateTyped<std::string>(variables);
            // None deliberately selects no asset; an error stays visible.
            if (value.errors.empty() && value.value.IsEmpty())
                return;
            path = value.errors.empty() ? value.value.UncheckedGet<std::string>() : "";
            if (value.errors.empty() && path.empty())
                return;
        }
        if (!path.empty()) {
            identifier = SdfComputeAssetPathRelativeToLayer(layer, path);
            // A pattern is no file, so a search path in it has to be anchored through
            // its directory or, for UDIM, through an existing tile.
            if (std::string(kind) == "clip_template") {
                if (identifier == path)
                    identifier = anchored_template(path);
            } else if (UsdShadeUdimUtils::IsUdimIdentifier(path)) {
                resolved = UsdShadeUdimUtils::ResolveUdimPath(path, layer);
                if (identifier == path)
                    identifier = anchored_udim(path);
            } else
                resolved = ArGetResolver()
                               .Resolve(SdfLayer::SplitIdentifier(identifier).first)
                               .GetPathString();
        }
        found.insert({kind, authored, identifier, resolved});
    }
    SdfLayerRefPtr layer;
    VtDictionary variables;
    std::set<std::array<std::string, 4>> found;
};
} // namespace
USDM_API uint64_t usdm_layer_dependencies(const char *filename,
                                          uint64_t context) noexcept {
    return protect_owned([&] {
        require(filename && *filename, "Empty layer filename");
        preflight_local_crate(filename);
        // Without an explicit context use the one that UsdStage::Open creates.
        ArResolverContextBinder bind(
            context ? context_owner(context).value
                    : ArGetResolver().CreateDefaultContextForAsset(filename));
        auto layer = SdfLayer::FindOrOpen(filename);
        require(bool(layer), "Cannot open layer", ErrorKind::Io);
        auto result = std::make_unique<StringsOwner>();
        for (const auto &item : LayerDependencyScan(layer).run())
            result->values.insert(result->values.end(), item.begin(), item.end());
        return result;
    });
}
