// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
// Resolved lights, and what a render product asks of its camera.
#include <pxr/usd/usdGeom/camera.h>
#include <pxr/usd/usdLux/blackbody.h>
#include <pxr/usd/usdLux/lightAPI.h>
#include <pxr/usd/usdLux/shadowAPI.h>
#include <pxr/usd/usdLux/shapingAPI.h>
#include <pxr/usd/usdRender/product.h>
#include <pxr/usd/usdRender/settings.h>
#include <pxr/usd/usdRender/spec.h>
#include <pxr/usd/usdRender/var.h>

namespace {
struct RecordOwner {
    std::vector<double> numbers;
    std::vector<std::string> texts;
};
RecordOwner &record_owner(uint64_t h) {
    require(h, "Record is closed");
    return *reinterpret_cast<RecordOwner *>(h);
}
double number_input(const UsdPrim &p, const char *name, UsdTimeCode time) {
    VtValue value;
    const auto a = p.GetAttribute(TfToken(name));
    if (!a || !a.Get(&value, time))
        return std::numeric_limits<double>::quiet_NaN();
    if (value.IsHolding<bool>())
        return value.UncheckedGet<bool>();
    value.Cast<double>();
    require(value.IsHolding<double>(), "Light input <" + a.GetPath().GetString() + "> is not a number",
            ErrorKind::TypeMismatch);
    return value.UncheckedGet<double>();
}
GfVec3d color_input(const UsdPrim &p, const char *name, UsdTimeCode time) {
    GfVec3f value;
    const auto a = p.GetAttribute(TfToken(name));
    if (!a || !a.Get(&value, time))
        return GfVec3d(std::numeric_limits<double>::quiet_NaN());
    return GfVec3d(value);
}
void add_vector(RecordOwner &o, const GfVec3d &v) {
    o.numbers.insert(o.numbers.end(), {v[0], v[1], v[2]});
}
void add_asset(RecordOwner &o, const UsdPrim &p, const char *name, UsdTimeCode time) {
    SdfAssetPath value;
    if (const auto a = p.GetAttribute(TfToken(name)))
        a.Get(&value, time);
    o.texts.push_back(value.GetAuthoredPath());
    o.texts.push_back(value.GetEvaluatedPath());
    o.texts.push_back(value.GetResolvedPath());
}
std::string token_input(const UsdPrim &p, const char *name, UsdTimeCode time) {
    TfToken value;
    if (const auto a = p.GetAttribute(TfToken(name)))
        a.Get(&value, time);
    return value.GetString();
}
SdfPath first_target(const UsdRelationship &relationship) {
    SdfPathVector targets;
    if (relationship)
        relationship.GetForwardedTargets(&targets);
    return targets.empty() ? SdfPath() : targets[0];
}
// Same rules as UsdRenderComputeSpec, for products no settings prim lists.
void conform_aspect(const TfToken &policy, const GfVec2i &resolution, GfVec2f &aperture,
                    float &pixel_aspect) {
    if (!(resolution[0] > 0 && resolution[1] > 0 && std::isfinite(aperture[0]) &&
          aperture[0] > 0 && std::isfinite(aperture[1]) && aperture[1] > 0 &&
          std::isfinite(pixel_aspect) && pixel_aspect > 0))
        return;
    const float image = pixel_aspect * float(resolution[0]) / float(resolution[1]);
    const float camera = aperture[0] / aperture[1];
    if (!(std::isfinite(image) && image > 0 && std::isfinite(camera) && camera > 0))
        return;
    const auto width = [&] { aperture[0] = aperture[1] * image; };
    const auto height = [&] { aperture[1] = aperture[0] / image; };
    if (policy == UsdRenderTokens->adjustPixelAspectRatio)
        pixel_aspect = camera * float(resolution[1]) / float(resolution[0]);
    else if (policy == UsdRenderTokens->adjustApertureHeight)
        height();
    else if (policy == UsdRenderTokens->adjustApertureWidth)
        width();
    else if (policy == UsdRenderTokens->expandAperture)
        camera > image ? height() : width();
    else if (policy == UsdRenderTokens->cropAperture)
        camera > image ? width() : height();
}
UsdRenderSpec::Product read_product(const UsdRenderProduct &product, UsdTimeCode time) {
    UsdRenderSpec::Product result;
    result.renderProductPath = product.GetPath();
    result.cameraPath = first_target(product.GetCameraRel());
    result.pixelAspectRatio = 1.0f;
    product.GetProductTypeAttr().Get(&result.type, time);
    product.GetProductNameAttr().Get(&result.name, time);
    product.GetResolutionAttr().Get(&result.resolution, time);
    product.GetPixelAspectRatioAttr().Get(&result.pixelAspectRatio, time);
    product.GetAspectRatioConformPolicyAttr().Get(&result.aspectRatioConformPolicy, time);
    GfVec4f window(0, 0, 1, 1);
    product.GetDataWindowNDCAttr().Get(&window, time);
    result.dataWindowNDC = GfRange2f(GfVec2f(window[0], window[1]), GfVec2f(window[2], window[3]));
    // Like UsdRenderComputeSpec, ignore the deprecated instantaneousShutter.
    result.disableMotionBlur = false;
    result.disableDepthOfField = false;
    product.GetDisableMotionBlurAttr().Get(&result.disableMotionBlur, time);
    product.GetDisableDepthOfFieldAttr().Get(&result.disableDepthOfField, time);
    return result;
}
void add_product(RecordOwner &o, const UsdStageRefPtr &stage, UsdRenderSpec::Product product,
                 const std::vector<UsdRenderSpec::RenderVar> &vars, UsdTimeCode time, bool conform) {
    const auto camera = UsdGeomCamera(stage->GetPrimAtPath(
        product.cameraPath.IsEmpty() ? SdfPath::AbsoluteRootPath() : product.cameraPath));
    if (conform && camera) {
        camera.GetHorizontalApertureAttr().Get(&product.apertureSize[0], time);
        camera.GetVerticalApertureAttr().Get(&product.apertureSize[1], time);
        conform_aspect(product.aspectRatioConformPolicy, product.resolution, product.apertureSize,
                       product.pixelAspectRatio);
    }
    const auto low = product.dataWindowNDC.GetMin(), high = product.dataWindowNDC.GetMax();
    for (const double value :
         {double(product.resolution[0]), double(product.resolution[1]),
          double(product.pixelAspectRatio), double(product.apertureSize[0]),
          double(product.apertureSize[1]), double(low[0]), double(low[1]), double(high[0]),
          double(high[1]), double(product.disableMotionBlur), double(product.disableDepthOfField),
          double(vars.size())})
        o.numbers.push_back(value);
    // An unresolved camera leaves its path visible and the aperture at zero.
    o.texts.insert(o.texts.end(),
                   {product.renderProductPath.GetString(), product.cameraPath.GetString(),
                    product.type.GetString(), product.name.GetString(),
                    product.aspectRatioConformPolicy.GetString()});
    for (const auto &var : vars)
        o.texts.insert(o.texts.end(), {var.renderVarPath.GetString(), var.dataType.GetString(),
                                       var.sourceName, var.sourceType.GetString()});
}
} // namespace

USDM_API uint64_t usdm_light_read(uint64_t h, const char *path, double t, int32_t d) noexcept {
    return protect_owned([&] {
        const auto time = time_code(t, d);
        const auto p = prim(h, path);
        const UsdLuxLightAPI light(p);
        require(p.HasAPI<UsdLuxLightAPI>(), "Prim has no LightAPI", ErrorKind::TypeMismatch);
        auto result = std::make_unique<RecordOwner>();
        auto &o = *result;
        o.numbers.resize(16);
        copy_matrix(o.numbers.data(), UsdGeomXformCache(time).GetLocalToWorldTransform(p));
        const auto color = color_input(p, "inputs:color", time);
        const auto intensity = number_input(p, "inputs:intensity", time);
        const auto exposure = number_input(p, "inputs:exposure", time);
        const auto tinted = number_input(p, "inputs:enableColorTemperature", time);
        const auto temperature = number_input(p, "inputs:colorTemperature", time);
        auto emission = color * intensity * std::exp2(exposure);
        if (tinted == 1) {
            // OpenUSD's blackbody table lookup segfaults on NaN temperatures.
            if (std::isnan(temperature))
                emission = GfVec3d(std::numeric_limits<double>::quiet_NaN());
            else
                emission = GfCompMult(
                    emission, GfVec3d(UsdLuxBlackbodyTemperatureAsRgb(float(temperature))));
        }
        add_vector(o, color);
        add_vector(o, emission);
        for (const double value : {intensity, exposure, tinted, temperature})
            o.numbers.push_back(value);
        for (const char *name :
             {"inputs:diffuse", "inputs:specular", "inputs:normalize", "inputs:radius",
              "inputs:length", "inputs:width", "inputs:height", "inputs:angle", "treatAsPoint",
              "treatAsLine", "inputs:shaping:cone:angle", "inputs:shaping:cone:softness",
              "inputs:shaping:focus", "inputs:shadow:enable"})
            o.numbers.push_back(number_input(p, name, time));
        o.texts.push_back(p.GetTypeName().GetString());
        o.texts.push_back(token_input(p, "inputs:texture:format", time));
        add_asset(o, p, "inputs:texture:file", time);
        add_asset(o, p, "inputs:shaping:ies:file", time);
        // Files from before OpenUSD 21.02 lack the namespace; the SDK ignores them.
        for (const auto &a : p.GetAuthoredAttributes()) {
            const auto name = a.GetName().GetString();
            const auto input = p.GetAttribute(TfToken("inputs:" + name));
            if (input && !input.HasAuthoredValue() && a.HasAuthoredValue())
                o.texts.push_back(name);
        }
        return result;
    });
}
USDM_API uint64_t usdm_render_product_read(uint64_t h, const char *path, double t,
                                           int32_t d) noexcept {
    return protect_owned([&] {
        const auto time = time_code(t, d);
        const auto product = UsdRenderProduct(prim(h, path));
        require(bool(product), "Expected a RenderProduct", ErrorKind::TypeMismatch);
        const auto stage = owner(h).stage;
        SdfPathVector ordered;
        product.GetOrderedVarsRel().GetForwardedTargets(&ordered);
        std::vector<UsdRenderSpec::RenderVar> vars;
        for (const auto &target : ordered) {
            const auto var = UsdRenderVar(stage->GetPrimAtPath(target));
            require(bool(var), "Render variable <" + target.GetString() + "> does not exist",
                    ErrorKind::InvalidData);
            UsdRenderSpec::RenderVar item;
            item.renderVarPath = target;
            var.GetDataTypeAttr().Get(&item.dataType, time);
            var.GetSourceNameAttr().Get(&item.sourceName, time);
            var.GetSourceTypeAttr().Get(&item.sourceType, time);
            vars.push_back(std::move(item));
        }
        auto result = std::make_unique<RecordOwner>();
        add_product(*result, stage, read_product(product, time), vars, time, true);
        return result;
    });
}
USDM_API uint64_t usdm_render_settings_read(uint64_t h, const char *path) noexcept {
    return protect_owned([&] {
        const auto settings = UsdRenderSettings(prim(h, path));
        require(bool(settings), "Expected RenderSettings", ErrorKind::TypeMismatch);
        const auto spec = UsdRenderComputeSpec(settings, {});
        auto result = std::make_unique<RecordOwner>();
        for (const auto &product : spec.products) {
            std::vector<UsdRenderSpec::RenderVar> vars;
            for (const auto index : product.renderVarIndices)
                vars.push_back(spec.renderVars.at(index));
            add_product(*result, owner(h).stage, product, vars, UsdTimeCode::Default(), false);
        }
        return result;
    });
}
USDM_API void usdm_record_close(uint64_t h) noexcept { delete reinterpret_cast<RecordOwner *>(h); }
USDM_API int32_t usdm_record_info(uint64_t h, uint64_t *out, int64_t size) noexcept {
    return protect(
        [&] {
            write_batch_buffers(out, size, record_owner(h).numbers);
            return int32_t(0);
        },
        int32_t(-1));
}
USDM_API uint64_t usdm_record_texts(uint64_t h) noexcept {
    return protect_owned([&] {
        auto result = std::make_unique<StringsOwner>();
        result->values = record_owner(h).texts;
        return result;
    });
}
