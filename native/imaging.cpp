// SPDX-FileCopyrightText: 2026 henlamp
// SPDX-License-Identifier: MIT
// Optional Hydra module. Core scene consumers do not link this library.
#include <pxr/pxr.h>
#include "error_bridge.h"
#include <pxr/base/gf/half.h>
#include <pxr/base/tf/errorMark.h>
#include <pxr/base/tf/diagnosticMgr.h>
#include <pxr/base/tf/warning.h>
#include <pxr/usd/usd/stage.h>
#include <pxr/usd/usdGeom/camera.h>
#include <pxr/usd/usdGeom/metrics.h>
#include <pxr/base/gf/camera.h>
#include <pxr/base/gf/frustum.h>
#include <pxr/usdImaging/usdImagingGL/engine.h>
#include <pxr/imaging/hgi/hgi.h>
#include <pxr/imaging/hgi/texture.h>
#include <pxr/imaging/cameraUtil/conformWindow.h>
#include <pxr/imaging/hgi/tokens.h>
#include <pxr/imaging/hd/renderBuffer.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <stdexcept>
#include <string>
#include <sstream>
#include <thread>
#include <type_traits>
#include <utility>
#include <vector>
#if defined(__APPLE__)
#include <pthread.h>
#elif defined(__linux__)
#include <sys/syscall.h>
#include <unistd.h>
#endif

PXR_NAMESPACE_USING_DIRECTIVE
UsdStageRefPtr usdm_internal_stage(uint64_t handle);
#define USDM_IMAGE_API extern "C" __attribute__((visibility("default")))
namespace {
using usd_mojo_native::ErrorKind;
using usd_mojo_native::BridgeError;
using usd_mojo_native::require;
thread_local usd_mojo_native::ErrorState image_error;
class RenderWarnings final : public TfDiagnosticMgr::Delegate {
    std::mutex mutex;
    std::string message;
public:
    RenderWarnings() { TfDiagnosticMgr::GetInstance().AddDelegate(this); }
    ~RenderWarnings() override { TfDiagnosticMgr::GetInstance().RemoveDelegate(this); }
    void IssueError(const TfError &) override {}
    void IssueStatus(const TfStatus &) override {}
    void IssueFatalError(const TfCallContext &, const std::string &) override { std::abort(); }
    void IssueWarning(const TfWarning &warning) override {
        std::lock_guard<std::mutex> guard(mutex);
        message += warning.GetCommentary() + "\n";
    }
    std::string text() { std::lock_guard<std::mutex> guard(mutex); return message; }
};
struct ImageOwner {
    int width, height;
    bool converged;
    std::vector<float> pixels;
};
struct RenderSessionOwner {
    UsdStageRefPtr stage;
    HgiUniquePtr hgi;
    // Destroy the engine before its Hgi driver and source stage.
    std::unique_ptr<UsdImagingGLEngine> engine;
    std::thread::id thread = std::this_thread::get_id();
    int width, height;
    uint64_t frame = 0;
    bool has_frame = false, converged = false;
    GfMatrix4d view, projection;
    double meters_per_unit = 1, near_plane = 0, far_plane = 0;
    bool perspective = true;
    RenderSessionOwner *pending_next = nullptr;
};
bool on_main_thread() noexcept {
#if defined(__APPLE__)
    return pthread_main_np() != 0;
#elif defined(__linux__)
    return syscall(SYS_gettid) == getpid();
#else
    return false;
#endif
}
// A misplaced move must not destroy GPU state on a foreign thread.
std::atomic<RenderSessionOwner *> pending_close{nullptr};
void drain_pending_close() noexcept {
    if (!on_main_thread()) return;
    auto *session = pending_close.exchange(nullptr, std::memory_order_acquire);
    while (session) {
        auto *next = session->pending_next;
        delete session;
        session = next;
    }
}
template<class F, class T> T image_protect(F &&f, T failure) noexcept {
    return image_error.protect([&]() {
        TfErrorMark mark;
        RenderWarnings warnings;
        auto result = f();
        if (!mark.IsClean()) {
            std::string message;
            for (const auto &error : mark) message += error.GetCommentary() + "\n";
            mark.Clear();
            throw BridgeError(ErrorKind::Sdk, message);
        }
        const auto message = warnings.text();
        if (!message.empty()) throw BridgeError(ErrorKind::Sdk, message);
        return result;
    }, std::move(failure));
}
template<class F> uint64_t image_owned(F &&f) noexcept {
    using Owner = decltype(f());
    auto result = image_protect(std::forward<F>(f), Owner{});
    return reinterpret_cast<uint64_t>(result.release());
}
RenderSessionOwner &session_owner(uint64_t h) {
    require(h != 0, "Render session is closed");
    auto &session = *reinterpret_cast<RenderSessionOwner *>(h);
    require(session.thread == std::this_thread::get_id(),
                  "Render session must be used on its creating thread");
    drain_pending_close();
    return session;
}
std::unique_ptr<RenderSessionOwner> open_session(uint64_t stage, const char *renderer,
                                               int width, int height) {
    require(on_main_thread(), "Render sessions must be created on the main thread");
    drain_pending_close();
    require(renderer != nullptr, "Renderer argument is required");
    require(width > 0 && height > 0 && width <= 8192 && height <= 8192 &&
                  int64_t(width) * height <= 16777216, "Render size exceeds the 16 megapixel limit");
    if (*renderer) {
        const auto plugins = UsdImagingGLEngine::GetRendererPlugins();
        require(std::find(plugins.begin(), plugins.end(), TfToken(renderer)) != plugins.end(),
                      "Requested renderer plugin is not installed", ErrorKind::NotFound);
    }
    auto result = std::make_unique<RenderSessionOwner>();
    result->stage = usdm_internal_stage(stage);
    result->width = width; result->height = height;
    require(Hgi::IsSupported(), "No supported platform Hgi device; the OpenGL backend requires a current OpenGL 4.5+ context", ErrorKind::Unsupported);
    result->hgi = Hgi::CreatePlatformDefaultHgi();
    require(bool(result->hgi), "Cannot create platform Hgi device", ErrorKind::Unsupported);
    UsdImagingGLEngine::Parameters config;
    config.driver = HdDriver{HgiTokens->renderDriver, VtValue(result->hgi.get())};
    config.rendererPluginId = TfToken(renderer);
    config.gpuEnabled = true;
    config.allowAsynchronousSceneProcessing = false;
    result->engine = std::make_unique<UsdImagingGLEngine>(config);
    result->engine->SetEnablePresentation(false);
    result->engine->SetRenderBufferSize(GfVec2i(width, height));
    result->engine->SetRenderViewport(GfVec4d(0, 0, width, height));
    require(result->engine->SetRendererAov(TfToken("color")), "Renderer has no color AOV", ErrorKind::Unsupported);
    return result;
}
TfTokenVector exposed_aovs(const RenderSessionOwner &session) {
    auto names=session.engine->GetRendererAovs();
    // In OpenUSD 26.08 the engine's candidate list omits Storm's instanceId
    // descriptor, although the renderer implements it.
    const TfToken instance("instanceId");
    if(session.engine->GetCurrentRendererId()==TfToken("HdStormRendererPlugin") && std::find(names.begin(),names.end(),instance)==names.end()) names.push_back(instance);
    return names;
}
void render_frame(RenderSessionOwner &session, const char *camera, double time,
                  int default_time, int iterations, int lighting) {
    session.has_frame = false;
    session.converged = false;
    require(camera && *camera, "Camera argument is required");
    require(iterations > 0 && iterations <= 256, "Render iteration limit must be 1..256");
    require((default_time == 0 || default_time == 1) &&
                  (default_time || std::isfinite(time)) && (lighting == 0 || lighting == 1),
                  "Invalid render time or flags");
    require(SdfPath::IsValidPathString(camera), "Invalid camera path");
    const SdfPath camera_path(camera);
    require(camera_path.IsAbsolutePath() && camera_path.IsPrimPath(), "Expected an absolute camera prim path");
    const auto camera_prim = session.stage->GetPrimAtPath(camera_path);
    require(bool(camera_prim), "Render camera does not exist", ErrorKind::NotFound);
    const auto cam = UsdGeomCamera(camera_prim);
    require(bool(cam), "Render prim is not a Camera", ErrorKind::TypeMismatch);
    const auto tc = default_time ? UsdTimeCode::Default() : UsdTimeCode(time);
    auto frustum=cam.GetCamera(tc).GetFrustum();
    CameraUtilConformWindow(&frustum,CameraUtilMatchVertically,double(session.width)/session.height);
    session.view=frustum.ComputeViewMatrix();
    session.projection=frustum.ComputeProjectionMatrix();
    session.meters_per_unit=UsdGeomGetStageMetersPerUnit(session.stage);
    session.near_plane=frustum.GetNearFar().GetMin(); session.far_plane=frustum.GetNearFar().GetMax();
    session.perspective=frustum.GetProjectionType()==GfFrustum::Perspective;
    // Use the scene camera rather than duplicating its state in a free camera.
    // Hydra tracks time, transforms and clip-plane removal through USD notices.
    session.engine->SetCameraPath(cam.GetPath());
    session.engine->SetWindowPolicy(CameraUtilMatchVertically);
    UsdImagingGLRenderParams params;
    params.frame = tc;
    params.enableLighting = lighting != 0;
    params.enableSceneLights = lighting != 0;
    params.enableSceneMaterials = true;
    params.clearColor = GfVec4f(0, 0, 0, 0);
    params.colorCorrectionMode = TfToken("disabled");
    for (int i = 0; i < iterations; ++i) {
        session.engine->Render(session.stage->GetPseudoRoot(), params);
        if (session.engine->IsConverged()) break;
    }
    session.converged = session.engine->IsConverged();
    session.has_frame = true;
}
template<class T> void read_typed_aov(RenderSessionOwner &session, const char *name,
                                      HdFormat component, T *output, int64_t count,
                                      bool color = false) {
    require(session.has_frame, "Render a frame before readback");
    if (color) require(output && count == int64_t(session.width) * session.height * 4,
                       "Image output extent mismatch");
    require(name && *name && output, "AOV name and destination are required");
    auto buffer = session.engine->GetAovRenderBuffer(TfToken(name));
    require(buffer, color ? "Renderer did not expose its color buffer" : "AOV is not available in this frame",
            color ? ErrorKind::Sdk : ErrorKind::Unsupported);
    require(buffer->GetWidth() == unsigned(session.width) &&
            buffer->GetHeight() == unsigned(session.height) && buffer->GetDepth() == 1,
            "Renderer returned a different AOV extent", ErrorKind::InvalidData);
    const auto format = buffer->GetFormat();
    if (color) require(format == HdFormatFloat32Vec4 || format == HdFormatFloat16Vec4 ||
                       format == HdFormatUNorm8Vec4, "Unsupported renderer color format", ErrorKind::Unsupported);
    const auto channels = HdGetComponentCount(format);
    const auto source_type = HdGetComponentFormat(format);
    if constexpr (std::is_same_v<T, int32_t>) {
        // Metal's multisample integer resolve can corrupt ID bits. Do not
        // truncate or reinterpret the result: require a single-sample AOV.
        require(session.hgi->GetAPIName().GetString() != "Metal" || !buffer->IsMultiSampled(),
                "Metal integer AOVs require HDX_MSAA_SAMPLE_COUNT=1 before process startup",
                ErrorKind::Unsupported);
    }
    const auto component_bytes = source_type == HdFormatFloat16 ? 2 :
        (source_type == HdFormatUNorm8 || source_type == HdFormatSNorm8) ? 1 : 4;
    const bool convertible = std::is_same_v<T, float> &&
        (source_type == HdFormatFloat16 || source_type == HdFormatUNorm8 || source_type == HdFormatSNorm8);
    require((source_type == component || convertible) && channels >= 1 && channels <= 4 &&
            HdDataSizeOfFormat(format) == channels * size_t(component_bytes),
            "AOV component format does not match destination type", ErrorKind::Unsupported);
    const auto expected = int64_t(session.width) * session.height * int64_t(channels);
    require(count == expected, "AOV output extent mismatch");
    buffer->Resolve();
    const auto data = buffer->Map();
    struct Unmap { HdRenderBuffer *buffer; ~Unmap() { buffer->Unmap(); } } unmap{buffer};
    require(data != nullptr, "Cannot map AOV buffer", ErrorKind::Sdk);
    const auto src = reinterpret_cast<uintptr_t>(data);
    const auto dst = reinterpret_cast<uintptr_t>(output);
    const auto source_bytes = uint64_t(count) * component_bytes;
    const auto output_bytes = uint64_t(count) * sizeof(T);
    require(dst >= src ? dst - src >= source_bytes : src - dst >= output_bytes,
            "AOV output aliases renderer storage");
    if constexpr (std::is_same_v<T, float>) {
        auto copy = [&](auto component_at) {
            if (color) {
                for (int64_t i = 0; i < count; ++i)
                    require(std::isfinite(component_at(i)), "Renderer returned a nonfinite color component", ErrorKind::InvalidData);
            }
            for (int64_t i = 0; i < count; ++i) output[i] = component_at(i);
        };
        if (source_type == HdFormatFloat16) {
            copy([&](int64_t i) { return float(static_cast<const GfHalf *>(data)[i]); });
            return;
        }
        if (source_type == HdFormatUNorm8) {
            copy([&](int64_t i) { return float(static_cast<const uint8_t *>(data)[i]) / 255.0f; });
            return;
        }
        if (source_type == HdFormatSNorm8) {
            copy([&](int64_t i) { return std::max(-1.0f, float(static_cast<const int8_t *>(data)[i]) / 127.0f); });
            return;
        }
        if (color) {
            copy([&](int64_t i) { return static_cast<const float *>(data)[i]; });
            return;
        }
    }
    std::memcpy(output, data, size_t(output_bytes));
}
void read_pixels(RenderSessionOwner &session, float *output, int64_t count) {
    read_typed_aov(session, "color", HdFormatFloat32, output, count, true);
}
std::unique_ptr<ImageOwner> capture_image(RenderSessionOwner &session) {
    require(session.has_frame, "Render a frame before readback");
    auto result = std::make_unique<ImageOwner>();
    result->width = session.width; result->height = session.height;
    result->converged = session.converged;
    result->pixels.resize(size_t(session.width) * session.height * 4);
    read_pixels(session, result->pixels.data(), int64_t(result->pixels.size()));
    return result;
}
}
USDM_IMAGE_API int64_t usdm_image_error(char *buffer, int64_t size) noexcept {
    if (size < 0 || (size && !buffer)) return -1;
    auto n = int64_t(image_error.message.size());
    if (size) {
        if (size <= n) return -1;
        std::memcpy(buffer, image_error.message.c_str(), size_t(n + 1));
    }
    return n;
}
USDM_IMAGE_API int32_t usdm_image_error_kind() noexcept {
    return static_cast<int32_t>(image_error.kind);
}
USDM_IMAGE_API int64_t usdm_render_session_text(uint64_t h, int32_t field, char *out, int64_t size) noexcept {
    return image_protect([&] {
        require(size >= 0 && (!size || out) && (field >= 0 && field <= 2), "Invalid render metadata query");
        const auto &session = session_owner(h);
        std::string text;
        if (field == 0) text = session.hgi->GetAPIName().GetString();
        else if (field == 1) text = session.engine->GetCurrentRendererId().GetString();
        else for (const auto &aov : exposed_aovs(session))
            text += aov.GetString() + "\n";
        const auto needed = int64_t(text.size()) + 1;
        if (size) {
            require(size >= needed, "Render metadata buffer is too small");
            std::memcpy(out, text.c_str(), size_t(needed));
        }
        return needed;
    }, int64_t(-1));
}
USDM_IMAGE_API uint64_t usdm_render_session_open(uint64_t stage, const char *renderer,
                                               int32_t width, int32_t height) noexcept {
    return image_owned([&] { return open_session(stage, renderer, width, height); });
}
USDM_IMAGE_API void usdm_render_session_close(uint64_t h) noexcept {
    auto *session = reinterpret_cast<RenderSessionOwner *>(h);
    if (!session) return;
    if (on_main_thread()) {
        drain_pending_close();
        delete session;
    } else {
        auto *head = pending_close.load(std::memory_order_relaxed);
        do { session->pending_next = head; }
        while (!pending_close.compare_exchange_weak(head, session,
                                                     std::memory_order_release,
                                                     std::memory_order_relaxed));
    }
}
USDM_IMAGE_API int32_t usdm_render_session_try_close(uint64_t h) noexcept {
    return image_error.protect([&] {
        require(on_main_thread(), "Render sessions must be closed on the main thread");
        usdm_render_session_close(h);
        return int32_t(0);
    }, int32_t(-1));
}
USDM_IMAGE_API int32_t usdm_render_session_render(uint64_t h, const char *camera,
        double time, int32_t default_time, int32_t iterations, int32_t lighting) noexcept {
    RenderSessionOwner *attempted = nullptr;
    const auto result = image_protect([&] {
        attempted = &session_owner(h);
        render_frame(*attempted, camera, time, default_time, iterations, lighting);
        return int32_t(0);
    }, int32_t(-1));
    if (attempted) {
        if (result == 0) ++attempted->frame;
        else { attempted->has_frame = false; attempted->converged = false; }
    }
    return result;
}
USDM_IMAGE_API int32_t usdm_render_session_info(uint64_t h, uint64_t *info, int64_t count) noexcept {
    return image_protect([&] {
        require(info && count == 5, "Invalid render session metadata buffer");
        const auto &session = session_owner(h);
        info[0] = session.width; info[1] = session.height; info[2] = session.frame;
        info[3] = session.has_frame; info[4] = session.converged;
        return int32_t(0);
    }, int32_t(-1));
}
USDM_IMAGE_API int32_t usdm_render_session_calibration(uint64_t h,double *output,int64_t count) noexcept {
    return image_protect([&] {
        auto &s=session_owner(h); require(s.has_frame,"Render a frame before reading calibration");
        require(output&&count==38,"Invalid calibration extent");
        require(std::isfinite(s.meters_per_unit)&&s.meters_per_unit>0,"Invalid stage distance units",ErrorKind::InvalidData);
        for(int row=0;row<4;++row) for(int col=0;col<4;++col) {output[row*4+col]=s.view[row][col]; output[16+row*4+col]=s.projection[row][col];}
        output[32]=s.meters_per_unit;output[33]=s.near_plane;output[34]=s.far_plane;output[35]=s.perspective?1:0;
        output[36]=s.width;output[37]=s.height;
        return int32_t(0);
    },int32_t(-1));
}
USDM_IMAGE_API int32_t usdm_render_session_texture(uint64_t h,const char *name,uint64_t *output,int64_t count) noexcept {
    return image_protect([&] {
        auto &s=session_owner(h); require(s.has_frame,"Render a frame before reading a texture");
        require(name&&*name&&output&&count==7,"Invalid texture query");
        auto texture=s.engine->GetAovTexture(TfToken(name));
        if (!texture) {
            auto *buffer=s.engine->GetAovRenderBuffer(TfToken(name));
            require(buffer,"Renderer did not expose an AOV buffer",ErrorKind::Unsupported);
            auto resource=buffer->GetResource(false);
            if(resource.IsHolding<HgiTextureHandle>()) texture=resource.UncheckedGet<HgiTextureHandle>();
        }
        require(bool(texture),"Renderer did not expose a GPU texture",ErrorKind::Unsupported);
        const auto *resource=texture.Get(); const auto &desc=resource->GetDescriptor();
        auto raw=resource->GetRawResource(); require(raw!=0,"Renderer did not expose a native resource",ErrorKind::Unsupported);
        output[0]=raw;output[1]=desc.dimensions[0];output[2]=desc.dimensions[1];output[3]=desc.dimensions[2];output[4]=uint64_t(desc.format);output[5]=uint64_t(desc.sampleCount);output[6]=resource->GetByteSizeOfResource();
        return int32_t(0);
    },int32_t(-1));
}
USDM_IMAGE_API uint64_t usdm_render_session_readback(uint64_t h) noexcept {
    return image_owned([&] { return capture_image(session_owner(h)); });
}
USDM_IMAGE_API int32_t usdm_render_session_read_into(uint64_t h, float *output, int64_t count) noexcept {
    return image_protect([&] {
        read_pixels(session_owner(h), output, count);
        return int32_t(0);
    }, int32_t(-1));
}
USDM_IMAGE_API int32_t usdm_render_session_aovs(uint64_t h, const char *names) noexcept {
    return image_protect([&] {
        auto &session = session_owner(h);
        session.has_frame = false;
        session.converged = false;
        require(names && *names, "At least one AOV name is required");
        const auto available = exposed_aovs(session);
        std::istringstream input(names);
        TfTokenVector selected;
        std::string name;
        while (std::getline(input, name)) {
            TfToken token(name);
            require(!name.empty() && std::find(selected.begin(), selected.end(), token) == selected.end(),
                    "Empty or duplicate AOV name");
            require(std::find(available.begin(), available.end(), token) != available.end(),
                    "Renderer does not support the requested AOV", ErrorKind::Unsupported);
            selected.push_back(token);
        }
        require(session.engine->SetRendererAovs(selected), "Renderer rejected AOV selection", ErrorKind::Unsupported);
        return int32_t(0);
    }, int32_t(-1));
}
USDM_IMAGE_API int32_t usdm_render_session_float_aov(uint64_t h, const char *name,
                                                     float *output, int64_t count) noexcept {
    return image_protect([&] {
        read_typed_aov(session_owner(h), name, HdFormatFloat32, output, count);
        return int32_t(0);
    }, int32_t(-1));
}
USDM_IMAGE_API int32_t usdm_render_session_aov_info(uint64_t h, const char *name,
                                                     int64_t *info, int64_t count) noexcept {
    return image_protect([&] {
        auto &session = session_owner(h);
        require(session.has_frame, "Render a frame before inspecting outputs");
        require(name && *name && info && count == 4, "Invalid AOV metadata query");
        auto buffer = session.engine->GetAovRenderBuffer(TfToken(name));
        require(buffer, "AOV is not available in this frame", ErrorKind::Unsupported);
        const auto format = buffer->GetFormat();
        const auto type = HdGetComponentFormat(format);
        info[0] = buffer->GetWidth();
        info[1] = buffer->GetHeight();
        info[2] = HdGetComponentCount(format);
        info[3] = type == HdFormatFloat32 ? 1 : type == HdFormatInt32 ? 2 :
                  type == HdFormatFloat16 ? 3 : type == HdFormatUNorm8 ? 4 :
                  type == HdFormatSNorm8 ? 5 : 0;
        return int32_t(0);
    }, int32_t(-1));
}
USDM_IMAGE_API int32_t usdm_render_session_int_aov(uint64_t h, const char *name,
                                                   int32_t *output, int64_t count) noexcept {
    return image_protect([&] {
        read_typed_aov(session_owner(h), name, HdFormatInt32, output, count);
        return int32_t(0);
    }, int32_t(-1));
}
USDM_IMAGE_API int64_t usdm_render_session_decode_id(uint64_t h, int32_t prim_id,
        int32_t instance_id, char *out, int64_t capacity, int64_t *index) noexcept {
    return image_protect([&] {
        auto &session = session_owner(h);
        require(session.has_frame, "Render a frame before decoding IDs");
        require(prim_id >= 0 && instance_id >= -1 && index && capacity >= 0,
                "Invalid renderer ID query");
        SdfPath prim, instancer;
        int instance_index = -1;
        require(session.engine->DecodeIntersection(prim_id, instance_id, &prim,
                    &instancer, &instance_index) && !prim.IsEmpty(),
                "Renderer ID has no corresponding prim", ErrorKind::NotFound);
        auto p = prim.GetString();
        auto i = instancer.GetString();
        const auto needed = int64_t(p.size() + i.size() + 2);
        if (capacity) {
            require(out && capacity >= needed, "Renderer ID buffer is too small");
            std::memcpy(out, p.c_str(), p.size() + 1);
            std::memcpy(out + p.size() + 1, i.c_str(), i.size() + 1);
        }
        *index = instance_index;
        return needed;
    }, int64_t(-1));
}
USDM_IMAGE_API uint64_t usdm_image_render(uint64_t stage_handle, const char *camera,
        const char *renderer, int32_t width, int32_t height, double time,
        int32_t default_time, int32_t iterations, int32_t lighting) noexcept {
    return image_owned([&] {
        auto session = open_session(stage_handle, renderer, width, height);
        render_frame(*session, camera, time, default_time, iterations, lighting);
        return capture_image(*session);
    });
}
USDM_IMAGE_API int32_t usdm_image_info(uint64_t handle, uint64_t *info, int64_t count) noexcept {
    return image_protect([&] {
        require(handle && info && count == 5, "Invalid image metadata buffer");
        auto &image = *reinterpret_cast<ImageOwner *>(handle);
        info[0] = image.width; info[1] = image.height; info[2] = image.converged;
        info[3] = image.pixels.size(); info[4] = reinterpret_cast<uint64_t>(image.pixels.data());
        return int32_t(0);
    }, int32_t(-1));
}
USDM_IMAGE_API void usdm_image_close(uint64_t handle) noexcept { delete reinterpret_cast<ImageOwner *>(handle); }
USDM_IMAGE_API int64_t usdm_image_plugins(char *buffer, int64_t size) noexcept {
    return image_protect([&] {
        require(size >= 0 && (!size || buffer), "Invalid plugin-list buffer");
        std::string names;
        for (const auto &plugin : UsdImagingGLEngine::GetRendererPlugins()) names += plugin.GetString() + "\n";
        if (size) {
            require(size > int64_t(names.size()), "Plugin-list buffer is too small");
            std::memcpy(buffer, names.c_str(), names.size() + 1);
        }
        return int64_t(names.size());
    }, int64_t(-1));
}
