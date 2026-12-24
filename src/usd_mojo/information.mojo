# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Owned general USD information with SDK units and semantics."""


@fieldwise_init
struct AssetPathData(Copyable):
    """Authored text, the path after expression evaluation and the resolved
    path.

    The last two are empty if there is nothing to report.
    """

    var authored: String
    var evaluated: String
    var resolved: String


@fieldwise_init
struct StageInfo(ImplicitlyCopyable):
    """Time range in time codes and the composed stage rates."""

    var start_time: Float64
    var end_time: Float64
    var time_codes_per_second: Float64
    var frames_per_second: Float64
    var has_authored_range: Bool


@fieldwise_init
struct PrimInfo(Copyable):
    """Composed state of one prim.

    `prototype_path` is empty unless the prim is an instance or instance proxy.
    """

    var type_name: String
    var active: Bool
    var defined: Bool
    var abstract: Bool
    var loaded: Bool
    var has_payload: Bool
    var instance: Bool
    var instance_proxy: Bool
    var prototype_path: String


@fieldwise_init
struct PrimvarInfo(Copyable):
    """How primvar values map to the geometry.

    `unauthored_values_index` is -1 unless one index marks missing values.
    """

    var interpolation: String
    var element_size: Int
    var unauthored_values_index: Int
