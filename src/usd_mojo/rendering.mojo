# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Lights and render products as a renderer or a sensor needs them."""
from std.collections import Array, ImmSpan
from std.ffi import c_int, external_call
from .information import AssetPathData
from .stage import Stage, TimeCode, _validate_time
from .values import Vector3
from .errors import UsdError
from ._bridge import (
    _c_bytes,
    _packed_metadata,
    _take_strings,
    _unsafe_packed_view,
)


@fieldwise_init
struct LightData(Copyable):
    """Resolved inputs of one light; a number its type does not have is NaN.

    `emission` is color times intensity times two to the power of exposure, tinted
    by the color temperature if that is enabled. It does not contain `diffuse`,
    `specular` and the division by the area that `normalize` requests.
    `world_transform` is a row-major matrix; lights shine along their local -Z.

    `ignored_inputs` lists old names such as `intensity` whose `inputs:` successor
    has no value. The SDK ignores them, so the light uses defaults here.
    """

    var type_name: String
    var world_transform: List[Float64]
    var color: Vector3
    var emission: Vector3
    var intensity: Float64
    var exposure: Float64
    var enable_color_temperature: Bool
    var color_temperature: Float64
    var diffuse: Float64
    var specular: Float64
    var normalize: Bool
    var radius: Float64
    var length: Float64
    var width: Float64
    var height: Float64
    var angle: Float64
    var treat_as_point: Bool
    var treat_as_line: Bool
    var cone_angle: Float64
    var cone_softness: Float64
    var focus: Float64
    var casts_shadow: Bool
    var texture: AssetPathData
    var texture_format: String
    var ies_profile: AssetPathData
    var ignored_inputs: List[String]


@fieldwise_init
struct RenderVarData(Copyable):
    """One output of a render product, for example `distance_to_camera`."""

    var path: String
    var data_type: String
    var source_name: String
    var source_type: String


@fieldwise_init
struct RenderProductData(Copyable):
    """Image size, camera and outputs of one render product.

    `pixel_aspect_ratio` and the apertures already follow
    `aspect_ratio_conform_policy`; use these apertures instead of the camera's.
    They are 0 if `camera` names no camera prim. `data_window` is minimum XY and
    maximum XY relative to the image.
    """

    var path: String
    var camera: String
    var product_type: String
    var product_name: String
    var width: Int
    var height: Int
    var pixel_aspect_ratio: Float64
    var aspect_ratio_conform_policy: String
    var horizontal_aperture: Float64
    var vertical_aperture: Float64
    var data_window: List[Float64]
    var disable_motion_blur: Bool
    var disable_depth_of_field: Bool
    var variables: List[RenderVarData]


struct _Record(Movable):
    var handle: UInt64
    var info: Array[UInt64, 2]

    def __init__(out self, handle: UInt64) raises UsdError:
        self.handle = 0
        self.info = _packed_metadata[
            2, "usdm_record_info", "usdm_record_close"
        ](handle)
        self.handle = handle

    def __init__(out self, *, deinit move: Self):
        self.handle = move.handle
        self.info = move.info^

    def __deinit__(deinit self):
        if self.handle:
            external_call["usdm_record_close", NoneType](self.handle)

    def numbers(self) -> ImmSpan[Float64, origin_of(self)]:
        return _unsafe_packed_view[.float64, 2, origin_of(self)](self.info, 0)

    def texts(self) raises UsdError -> List[String]:
        return _take_strings(
            external_call["usdm_record_texts", UInt64](self.handle)
        )


def read_light(
    stage: Stage, path: String, time: TimeCode = .default
) raises UsdError -> LightData:
    """Read any prim with `LightAPI`; find them with
    `find_prims(stage, schema="LightAPI")`.

    Connected inputs give their own value, not that of the source. Light linking
    is in the collections `lightLink` and `shadowLink`; see `collection_members`.
    """
    _validate_time(time)
    var p = _c_bytes(path)
    var record = _Record(
        external_call["usdm_light_read", UInt64](
            stage._handle, p.unsafe_ptr(), time.value, c_int(time.is_default)
        )
    )
    var n = record.numbers()
    var texts = record.texts()
    var matrix = List[Float64](capacity=16)
    for i in range(16):
        matrix.append(n[i])
    var ignored = List[String]()
    for i in range(8, len(texts)):
        ignored.append(texts[i])
    return LightData(
        texts[0],
        matrix^,
        Vector3(n[16], n[17], n[18]),
        Vector3(n[19], n[20], n[21]),
        n[22],
        n[23],
        n[24] == 1,
        n[25],
        n[26],
        n[27],
        n[28] == 1,
        n[29],
        n[30],
        n[31],
        n[32],
        n[33],
        n[34] == 1,
        n[35] == 1,
        n[36],
        n[37],
        n[38],
        # Without ShadowAPI a light casts shadows.
        n[39] != 0,
        AssetPathData(texts[2], texts[3], texts[4]),
        texts[1],
        AssetPathData(texts[5], texts[6], texts[7]),
        ignored^,
    )


def _products(
    handle: UInt64,
) raises UsdError -> List[RenderProductData]:
    var record = _Record(handle)
    var n = record.numbers()
    var texts = record.texts()
    var result = List[RenderProductData]()
    var text = 0
    for i in range(0, len(n), 12):
        var variables = List[RenderVarData]()
        var count = Int(n[i + 11])
        for k in range(count):
            var at = text + 5 + 4 * k
            variables.append(
                RenderVarData(
                    texts[at], texts[at + 1], texts[at + 2], texts[at + 3]
                )
            )
        result.append(
            RenderProductData(
                texts[text],
                texts[text + 1],
                texts[text + 2],
                texts[text + 3],
                Int(n[i]),
                Int(n[i + 1]),
                n[i + 2],
                texts[text + 4],
                n[i + 3],
                n[i + 4],
                [n[i + 5], n[i + 6], n[i + 7], n[i + 8]],
                n[i + 9] == 1,
                n[i + 10] == 1,
                variables^,
            )
        )
        text += 5 + 4 * count
    return result^


def read_render_product(
    stage: Stage, path: String, time: TimeCode = .default
) raises UsdError -> RenderProductData:
    """Read one `RenderProduct` by itself, as simulators author them per sensor.

    Renderer settings of a vendor, such as `omni:rtx:`, are ordinary attributes;
    see `property_names` and `AttributeColumn`.
    """
    _validate_time(time)
    var p = _c_bytes(path)
    var result = _products(
        external_call["usdm_render_product_read", UInt64](
            stage._handle, p.unsafe_ptr(), time.value, c_int(time.is_default)
        )
    )
    return result[0].copy()


def read_render_settings(
    stage: Stage, path: String
) raises UsdError -> List[RenderProductData]:
    """Products that a `RenderSettings` prim lists, resolved by the SDK.

    A product takes over every value that it does not author itself from the
    settings.
    """
    var p = _c_bytes(path)
    return _products(
        external_call["usdm_render_settings_read", UInt64](
            stage._handle, p.unsafe_ptr()
        )
    )
