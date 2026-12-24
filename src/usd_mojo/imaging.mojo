# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Optional Hydra imaging. Link usd_mojo_imaging and call on the main thread."""
from std.ffi import c_int, external_call
from std.collections import Array, Dict, ImmSpan, MutSpan
from std.memory import Pointer, bitcast
from std.math import isfinite
from .stage import Stage, TimeCode, _validate_time
from .errors import UsdError, UsdErrorKind
from ._bridge import _c_bytes, _nonempty_lines


def _image_error() -> UsdError:
    var kind = UsdErrorKind(
        Int(external_call["usdm_image_error_kind", c_int]())
    )
    var probe = Array[UInt8, 1]()
    var size = external_call["usdm_image_error", Int64](
        probe.unsafe_ptr(), Int64(0)
    )
    if size < 0:
        return UsdError(.internal, "Cannot read Hydra error")
    var data = List[UInt8](length=Int(size) + 1, fill=0)
    var copied = external_call["usdm_image_error", Int64](
        data.unsafe_ptr(), Int64(len(data))
    )
    if copied != size:
        return UsdError(.internal, "Cannot copy Hydra error")
    return UsdError(kind, String(unsafe_from_utf8_ptr=data.unsafe_ptr()))


def renderer_plugins() raises UsdError -> List[String]:
    """Identifiers of the available Hydra renderers."""
    var probe = Array[UInt8, 1]()
    var size = external_call["usdm_image_plugins", Int64](
        probe.unsafe_ptr(), Int64(0)
    )
    if size < 0:
        raise _image_error()
    var data = List[UInt8](length=Int(size) + 1, fill=0)
    if (
        external_call["usdm_image_plugins", Int64](
            data.unsafe_ptr(), Int64(len(data))
        )
        < 0
    ):
        raise _image_error()
    return _nonempty_lines(String(unsafe_from_utf8_ptr=data.unsafe_ptr()))


def _validate_render(time: TimeCode, max_iterations: Int) raises UsdError:
    _validate_time(time)
    if max_iterations <= 0 or max_iterations > 256:
        raise UsdError(
            .invalid_argument, "Render iteration limit must be 1..256"
        )


@fieldwise_init
struct AovInfo(Copyable):
    """Native renderer extent and exact component type for the current frame."""

    var width: Int
    var height: Int
    var channels: Int
    var component_type: String


@fieldwise_init
struct RenderHit(Copyable):
    """Current-frame USD prim and optional instancer/index from renderer IDs."""

    var prim_path: String
    var instancer_path: String
    var instance_index: Int


@fieldwise_init
struct RenderCalibration(Copyable):
    """Actual frame projection and view, with bottom-left raster intrinsics."""

    var width: Int
    var height: Int
    var view: List[Float64]
    var projection: List[Float64]
    var meters_per_unit: Float64
    var near_plane: Float64
    var far_plane: Float64
    var perspective: Bool
    var fx: Float64
    var fy: Float64
    var cx: Float64
    var cy: Float64


@fieldwise_init
struct SegmentationFrame(Copyable):
    """Per-pixel labels index the unique hit table; -1 is background."""

    var width: Int
    var height: Int
    var labels: List[Int32]
    var hits: List[RenderHit]
    var includes_instances: Bool


@fieldwise_init
struct RenderTextureView[origin: Origin[mut=False]](Copyable):
    """Borrow a backend-specific native texture until the render session mutates.
    """

    var _session: Pointer[RenderSession, Self.origin]
    var _raw: UInt64
    var _frame: UInt64
    var backend: String
    var width: Int
    var height: Int
    var depth: Int
    var format_code: Int
    var samples: Int
    var byte_size: UInt64

    def unsafe_native_handle(self) raises UsdError -> UInt64:
        """Backend-native resource; caller must handle backend synchronization and lifetime.
        """
        var handle = self._session[unsafe_offset=0]._handle
        if not handle:
            raise UsdError(.invalid_argument, "Render session is closed")
        var info = Array[UInt64, 5]()
        if (
            external_call["usdm_render_session_info", c_int](
                handle, info.unsafe_ptr(), Int64(5)
            )
            < 0
        ):
            raise _image_error()
        if info[3] == 0 or info[2] != self._frame:
            raise UsdError(
                .invalid_argument,
                "Render texture belongs to an invalidated frame",
            )
        return self._raw


struct RenderSession(Movable):
    """Fixed-size offscreen renderer retaining its stage, Hgi and Hydra engine.

    Create, render, read and destroy on the main thread. render() submits work;
    readback/read_into can synchronize with the GPU. CPU snapshots are independent.
    """

    var _handle: UInt64
    var _has_frame: Bool
    var width: Int
    var height: Int
    var frame: UInt64
    var converged: Bool

    def __init__(
        out self,
        stage: Stage,
        width: Int,
        height: Int,
        *,
        renderer: String = "",
    ) raises UsdError:
        self._handle = 0
        self._has_frame = False
        self.width = 0
        self.height = 0
        self.frame = 0
        self.converged = False
        if (
            width <= 0
            or height <= 0
            or width > 8192
            or height > 8192
            or width * height > 16777216
        ):
            raise UsdError(
                .invalid_argument, "Render size exceeds the 16 megapixel limit"
            )
        var r = _c_bytes(renderer)
        self._handle = external_call["usdm_render_session_open", UInt64](
            stage._handle, r.unsafe_ptr(), c_int(width), c_int(height)
        )
        if not self._handle:
            raise _image_error()
        try:
            self._sync_info()
        except error:
            external_call["usdm_render_session_close", NoneType](self._handle)
            self._handle = 0
            raise error^

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self._has_frame = move._has_frame
        self.width = move.width
        self.height = move.height
        self.frame = move.frame
        self.converged = move.converged

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_render_session_close", NoneType](self._handle)

    def close(mut self) raises UsdError:
        """Release the renderer on the main thread before removing its context.
        """
        if self._handle:
            if (
                external_call["usdm_render_session_try_close", c_int](
                    self._handle
                )
                < 0
            ):
                raise _image_error()
            self._handle = 0
            self._has_frame = False
            self.converged = False

    def _text(self, field: Int) raises UsdError -> String:
        var probe = Array[UInt8, 1]()
        var size = external_call["usdm_render_session_text", Int64](
            self._handle, c_int(field), probe.unsafe_ptr(), Int64(0)
        )
        if size <= 0:
            raise _image_error()
        var data = List[UInt8](length=Int(size), fill=0)
        if (
            external_call["usdm_render_session_text", Int64](
                self._handle, c_int(field), data.unsafe_ptr(), size
            )
            < 0
        ):
            raise _image_error()
        return String(unsafe_from_utf8_ptr=data.unsafe_ptr())

    def backend(self) raises UsdError -> String:
        """Return the active Hgi API, such as Metal, OpenGL or Vulkan."""
        return self._text(0)

    def renderer(self) raises UsdError -> String:
        """Return the selected Hydra renderer plugin identifier."""
        return self._text(1)

    def available_aovs(self) raises UsdError -> List[String]:
        """Discover output names advertised by the active renderer."""
        return _nonempty_lines(self._text(2))

    def configure_aovs(mut self, names: List[String]) raises UsdError:
        """Select render outputs and invalidate the previous frame."""
        self._has_frame = False
        self.converged = False
        var text = String("")
        for name in names:
            if not name.byte_length() or "\n" in name:
                raise UsdError(.invalid_argument, "Invalid AOV name")
            text += name + "\n"
        var data = _c_bytes(text)
        if (
            external_call["usdm_render_session_aovs", c_int](
                self._handle, data.unsafe_ptr()
            )
            < 0
        ):
            raise _image_error()

    def aov_info(self, name: String) raises UsdError -> AovInfo:
        """Describe the selected AOV; other types have no typed readback."""
        if not self._has_frame:
            raise UsdError(.invalid_argument, "Render a frame before readback")
        var n = _c_bytes(name)
        var info = Array[Int64, 4]()
        if (
            external_call["usdm_render_session_aov_info", c_int](
                self._handle, n.unsafe_ptr(), info.unsafe_ptr(), Int64(4)
            )
            < 0
        ):
            raise _image_error()
        var dtype = String("other")
        if info[3] == 1:
            dtype = "float32"
        elif info[3] == 2:
            dtype = "int32"
        elif info[3] == 3:
            dtype = "float16"
        elif info[3] == 4:
            dtype = "unorm8"
        elif info[3] == 5:
            dtype = "snorm8"
        return AovInfo(Int(info[0]), Int(info[1]), Int(info[2]), dtype^)

    def read_float_aov_into(
        mut self, name: String, values: MutSpan[Float32, _]
    ) raises UsdError:
        """Read floating-point or normalized-byte AOVs into Float32."""
        if not self._has_frame:
            raise UsdError(.invalid_argument, "Render a frame before readback")
        var n = _c_bytes(name)
        if (
            external_call["usdm_render_session_float_aov", c_int](
                self._handle,
                n.unsafe_ptr(),
                values.unsafe_ptr(),
                Int64(len(values)),
            )
            < 0
        ):
            raise _image_error()

    def read_int_aov_into(
        mut self, name: String, values: MutSpan[Int32, _]
    ) raises UsdError:
        """Read an Int32 AOV without lossy conversion of renderer IDs."""
        if not self._has_frame:
            raise UsdError(.invalid_argument, "Render a frame before readback")
        var n = _c_bytes(name)
        if (
            external_call["usdm_render_session_int_aov", c_int](
                self._handle,
                n.unsafe_ptr(),
                values.unsafe_ptr(),
                Int64(len(values)),
            )
            < 0
        ):
            raise _image_error()

    def decode_id(
        self, prim_id: Int32, instance_id: Int32 = -1
    ) raises UsdError -> RenderHit:
        """Resolve Hydra IDs from the current frame; background IDs are rejected.
        """
        if not self._has_frame:
            raise UsdError(
                .invalid_argument, "Render a frame before decoding IDs"
            )
        var probe = Array[UInt8, 1]()
        var index = Array[Int64, 1]()
        var size = external_call["usdm_render_session_decode_id", Int64](
            self._handle,
            prim_id,
            instance_id,
            probe.unsafe_ptr(),
            Int64(0),
            index.unsafe_ptr(),
        )
        if size <= 0:
            raise _image_error()
        var data = List[UInt8](length=Int(size), fill=0)
        if (
            external_call["usdm_render_session_decode_id", Int64](
                self._handle,
                prim_id,
                instance_id,
                data.unsafe_ptr(),
                size,
                index.unsafe_ptr(),
            )
            != size
        ):
            raise _image_error()
        var path = String(unsafe_from_utf8_ptr=data.unsafe_ptr())
        var instancer = String(
            unsafe_from_utf8_ptr=data.unsafe_ptr().unsafe_offset(
                path.byte_length() + 1
            )
        )
        return RenderHit(path^, instancer^, Int(index[0]))

    def calibration(self) raises UsdError -> RenderCalibration:
        """Capture camera matrices and viewport calibration of the last rendered frame.
        """
        var data = Array[Float64, 38]()
        if (
            external_call["usdm_render_session_calibration", c_int](
                self._handle, data.unsafe_ptr(), Int64(38)
            )
            < 0
        ):
            raise _image_error()
        var view = List[Float64](capacity=16)
        var projection = List[Float64](capacity=16)
        for i in range(16):
            view.append(data[i])
            projection.append(data[16 + i])
        var width = Int(data[36])
        var height = Int(data[37])
        var perspective = data[35] != 0
        var fx = Float64(width) * projection[0] / 2
        var fy = Float64(height) * projection[5] / 2
        var cx = (
            Float64(width)
            * (1 - projection[8] if perspective else 1 + projection[12])
            / 2
        )
        var cy = (
            Float64(height)
            * (1 - projection[9] if perspective else 1 + projection[13])
            / 2
        )
        return RenderCalibration(
            width,
            height,
            view^,
            projection^,
            data[32],
            data[33],
            data[34],
            perspective,
            fx,
            fy,
            cx,
            cy,
        )

    def read_metric_depth_into(
        mut self, output: MutSpan[Float32, _]
    ) raises UsdError:
        """Read axial camera depth in metres; background is +inf, invalid samples NaN.
        """
        var cal = self.calibration()
        if len(output) != cal.width * cal.height:
            raise UsdError(.invalid_argument, "Metric depth extent mismatch")
        if self.renderer() != "HdStormRendererPlugin":
            raise UsdError(
                .unsupported,
                (
                    "Metric depth conversion requires the qualified Storm"
                    " convention"
                ),
            )
        self.read_float_aov_into("depth", output)
        for i in range(len(output)):
            var depth = Float64(output[i])
            if depth == 1:
                output[i] = bitcast[DType.float32](UInt32(0x7F800000))
            elif not isfinite(depth) or depth < 0 or depth > 1:
                output[i] = bitcast[DType.float32](UInt32(0x7FC00000))
            else:
                var ndc = 2 * depth - 1
                var denominator = ndc * cal.projection[11] - cal.projection[10]
                var distance = (
                    -(cal.projection[14] - ndc * cal.projection[15])
                    / denominator
                    * cal.meters_per_unit
                )
                output[i] = Float32(distance) if isfinite(
                    distance
                ) and distance >= 0 else bitcast[DType.float32](
                    UInt32(0x7FC00000)
                )

    def read_segmentation(
        mut self, *, instances: Bool = False
    ) raises UsdError -> SegmentationFrame:
        """Read object or instance segmentation and decode each unique ID pair once.
        """
        if instances and "instanceId" not in self.available_aovs():
            raise UsdError(
                .unsupported, "Renderer does not advertise instance IDs"
            )
        var count = self.width * self.height
        var prim_ids = List[Int32](length=count, fill=-1)
        var instance_ids = List[Int32](length=count, fill=-1)
        self.read_int_aov_into("primId", MutSpan(prim_ids))
        if instances:
            self.read_int_aov_into("instanceId", MutSpan(instance_ids))
        var labels = List[Int32](length=count, fill=-1)
        var hits = List[RenderHit]()
        var known = Dict[UInt64, Int32]()
        for i in range(count):
            if prim_ids[i] < 0:
                continue
            var key = (UInt64(UInt32(prim_ids[i])) << 32) | UInt64(
                UInt32(instance_ids[i])
            )
            if key not in known:
                known[key] = Int32(len(hits))
                hits.append(self.decode_id(prim_ids[i], instance_ids[i]))
            try:
                labels[i] = known[key]
            except:
                raise UsdError(.internal, "Missing segmentation label")
        return SegmentationFrame(
            self.width, self.height, labels^, hits^, instances
        )

    def texture_view(
        self, name: String
    ) raises UsdError -> RenderTextureView[origin_of(self)]:
        """Borrow an exposed GPU texture with no host readback or backend conversion.
        """
        var n = _c_bytes(name)
        var info = Array[UInt64, 7]()
        if (
            external_call["usdm_render_session_texture", c_int](
                self._handle, n.unsafe_ptr(), info.unsafe_ptr(), Int64(7)
            )
            < 0
        ):
            raise _image_error()
        return RenderTextureView(
            Pointer(to=self),
            info[0],
            self.frame,
            self.backend(),
            Int(info[1]),
            Int(info[2]),
            Int(info[3]),
            Int(info[4]),
            Int(info[5]),
            info[6],
        )

    def _sync_info(mut self) raises UsdError:
        var info = Array[UInt64, 5]()
        if (
            external_call["usdm_render_session_info", c_int](
                self._handle, info.unsafe_ptr(), Int64(5)
            )
            < 0
        ):
            raise _image_error()
        self.width = Int(info[0])
        self.height = Int(info[1])
        self.frame = info[2]
        self._has_frame = Bool(info[3])
        self.converged = Bool(info[4])

    def render(
        mut self,
        camera: String,
        time: TimeCode = .default,
        *,
        max_iterations: Int = 8,
        lighting: Bool = True,
    ) raises UsdError:
        """Render one frame. A failed attempt invalidates subsequent readback.
        """
        self._has_frame = False
        self.converged = False
        _validate_render(time, max_iterations)
        var c = _c_bytes(camera)
        if (
            external_call["usdm_render_session_render", c_int](
                self._handle,
                c.unsafe_ptr(),
                time.value,
                c_int(time.is_default),
                c_int(max_iterations),
                c_int(lighting),
            )
            < 0
        ):
            raise _image_error()
        self._sync_info()

    def render_rgbd_batch_into(
        mut self,
        cameras: List[String],
        rgba: MutSpan[Float32, _],
        depth: MutSpan[Float32, _],
        time: TimeCode = .default,
        *,
        max_iterations: Int = 8,
        lighting: Bool = True,
    ) raises UsdError -> List[CameraFrame]:
        """Reuse this session for ordered RGB-D frames with caller-owned storage.

        Configures color and depth AOVs. Depth is axial metres (Storm only).
        A render failure may leave earlier camera slices written.
        """
        _validate_render(time, max_iterations)
        var pixels = self.width * self.height
        if (
            pixels <= 0
            or len(depth) % pixels
            or len(depth) // pixels != len(cameras)
            or len(rgba) % (4 * pixels)
            or len(rgba) // (4 * pixels) != len(cameras)
        ):
            raise UsdError(.invalid_argument, "RGB-D batch extent mismatch")
        if self.renderer() != "HdStormRendererPlugin":
            raise UsdError(.unsupported, "RGB-D batch requires Storm")
        var frames = List[CameraFrame](capacity=len(cameras))
        if not len(cameras):
            return frames^
        self.configure_aovs([String("color"), String("depth")])
        for i in range(len(cameras)):
            self.render(
                cameras[i],
                time,
                max_iterations=max_iterations,
                lighting=lighting,
            )
            self.read_into(rgba[i * 4 * pixels : (i + 1) * 4 * pixels])
            self.read_metric_depth_into(depth[i * pixels : (i + 1) * pixels])
            frames.append(CameraFrame(self.calibration(), self.converged))
        return frames^

    def readback(mut self) raises UsdError -> RenderImage:
        """Read the last successful frame into an independent CPU image."""
        if not self._has_frame:
            raise UsdError(.invalid_argument, "Render a frame before readback")
        return RenderImage(self)

    def read_into(mut self, pixels: MutSpan[Float32, _]) raises UsdError:
        """Read into exact-sized caller storage; retain no pointer after return.
        """
        if not self._has_frame:
            raise UsdError(.invalid_argument, "Render a frame before readback")
        if len(pixels) != self.width * self.height * 4:
            raise UsdError(.invalid_argument, "Image output extent mismatch")
        if (
            external_call["usdm_render_session_read_into", c_int](
                self._handle, pixels.unsafe_ptr(), Int64(len(pixels))
            )
            < 0
        ):
            raise _image_error()


@fieldwise_init
struct CameraFrame(Copyable):
    """Calibration and convergence of one camera in an RGB-D batch."""

    var calibration: RenderCalibration
    var converged: Bool


struct RenderImage(Movable):
    """Owned linear Float32 RGBA from the renderer's color AOV, row order retained.

    A bounded render may be unconverged; callers must inspect converged. HDR
    channels are retained without clipping or display color conversion.
    """

    var _handle: UInt64
    var width: Int
    var height: Int
    var converged: Bool
    var _count: Int
    var _address: UInt64

    def __init__(
        out self,
        stage: Stage,
        camera: String,
        width: Int,
        height: Int,
        time: TimeCode = .default,
        *,
        renderer: String = "",
        max_iterations: Int = 8,
        lighting: Bool = True,
    ) raises UsdError:
        _validate_render(time, max_iterations)
        var session = RenderSession(stage, width, height, renderer=renderer)
        session.render(
            camera, time, max_iterations=max_iterations, lighting=lighting
        )
        self = Self(session)

    def __init__(out self, mut session: RenderSession) raises UsdError:
        self._handle = 0
        self.width = 0
        self.height = 0
        self.converged = False
        self._count = 0
        self._address = 0
        if not session._has_frame:
            raise UsdError(.invalid_argument, "Render a frame before readback")
        self._handle = external_call["usdm_render_session_readback", UInt64](
            session._handle
        )
        if not self._handle:
            raise _image_error()
        var info = Array[UInt64, 5]()
        if (
            external_call["usdm_image_info", c_int](
                self._handle, info.unsafe_ptr(), Int64(5)
            )
            < 0
        ):
            var error = _image_error()
            external_call["usdm_image_close", NoneType](self._handle)
            self._handle = 0
            raise error^
        self.width = Int(info[0])
        self.height = Int(info[1])
        self.converged = Bool(info[2])
        self._count = Int(info[3])
        self._address = info[4]

    def __init__(out self, *, deinit move: Self):
        self._handle = move._handle
        self.width = move.width
        self.height = move.height
        self.converged = move.converged
        self._count = move._count
        self._address = move._address

    def __deinit__(deinit self):
        if self._handle:
            external_call["usdm_image_close", NoneType](self._handle)

    def pixels(self) -> ImmSpan[Float32, origin_of(self)]:
        """Borrow the packed RGBA components."""
        return ImmSpan(
            unsafe_ptr=Pointer[Float32, origin_of(self)](
                unsafe_from_address=Int(self._address)
            ),
            length=self._count,
        )
