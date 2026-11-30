// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
#include <pxr/usd/ar/asset.h>
#include <pxr/usd/ar/resolverContextBinder.h>
#include <pxr/usd/sdf/layerUtils.h>

namespace {
struct AssetEntry {
    std::string path;
    std::shared_ptr<ArAsset> asset;
    size_t size;
    std::shared_ptr<const char> buffer;
};
struct AssetBatchOwner {
    std::vector<AssetEntry> assets;
    std::vector<size_t> indices;
};
AssetBatchOwner &asset_batch_owner(uint64_t h) {
    require(h, "Asset batch closed");
    return *reinterpret_cast<AssetBatchOwner *>(h);
}
} // namespace
USDM_API uint64_t usdm_asset_batch_open(uint64_t h, uint64_t paths, uint64_t limit,
                                        int32_t parallel) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<AssetBatchOwner>();
        auto &a = *result;
        auto stage = owner(h).stage;
        auto context = stage->GetPathResolverContext();
        ArResolverContextBinder binder(context);
        std::map<std::string, size_t> unique;
        uint64_t total = 0;
        for (const auto &path : strings_owner(paths).values) {
            require(!path.empty(), "Empty asset path");
            auto identifier = SdfComputeAssetPathRelativeToLayer(stage->GetRootLayer(), path);
            auto resolved = ArGetResolver().Resolve(identifier);
            require(!resolved.empty(), "Asset not resolved: " + path, ErrorKind::NotFound);
            auto key = resolved.GetPathString();
            auto inserted = unique.emplace(key, a.assets.size());
            a.indices.push_back(inserted.first->second);
            if (!inserted.second)
                continue;
            auto asset = ArGetResolver().OpenAsset(resolved);
            require(bool(asset), "Asset open failed: " + path, ErrorKind::Io);
            size_t size = asset->GetSize();
            require(size <= limit - total, "Asset budget exceeded", ErrorKind::Resource);
            total += size;
            a.assets.push_back({std::move(key), std::move(asset), size, {}});
        }
        capture_batch(a.assets.size(), parallel, [&](size_t i) {
            ArResolverContextBinder thread_context(context);
            auto &entry = a.assets[i];
            entry.buffer = entry.asset->GetBuffer();
            require(entry.buffer || entry.size == 0, "Asset buffer unavailable", ErrorKind::Io);
            require(entry.asset->GetSize() == entry.size, "Asset size changed during capture",
                    ErrorKind::Io);
        });
        return result;
    });
}
USDM_API void usdm_asset_batch_close(uint64_t h) noexcept {
    delete reinterpret_cast<AssetBatchOwner *>(h);
}
USDM_API uint64_t usdm_asset_batch_names(uint64_t h) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<StringsOwner>();
        auto &a = asset_batch_owner(h);
        for (auto i : a.indices)
            result->values.push_back(a.assets[i].path);
        return result;
    });
}
USDM_API int32_t usdm_asset_batch_info(uint64_t h, int64_t i, uint64_t *out) noexcept {
    return protect(
        [&] {
            auto &a = asset_batch_owner(h);
            require(out && i >= 0 && uint64_t(i) < a.indices.size(), "Asset index out of range");
            const auto &entry = a.assets[a.indices[size_t(i)]];
            out[0] = reinterpret_cast<uintptr_t>(entry.buffer.get());
            out[1] = entry.size;
            return int32_t(0);
        },
        int32_t(-1));
}
