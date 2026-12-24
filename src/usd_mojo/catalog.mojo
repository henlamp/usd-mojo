# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Capabilities of the linked SDK, including explicit unsupported marker types."""
from std.ffi import external_call
from .errors import UsdError
from ._bridge import _c_bytes, _take_strings, _take_value, _nonempty_lines
from .value import Value


@fieldwise_init
struct ValueTypeInfo(Copyable):
    """One registered USD value type.

    `readable_writable` states whether `Value` supports it, `native_view`
    whether `ArraySnapshot` does.
    """

    var name: String
    var cpp_type: String
    var role: String
    var is_array: Bool
    var readable_writable: Bool
    var native_view: Bool


def value_types() raises UsdError -> List[ValueTypeInfo]:
    """List all value types that the linked SDK registers, sorted by name."""
    var fields = _take_strings(external_call["usdm_value_types", UInt64]())
    if len(fields) % 6:
        raise UsdError(.internal, "Invalid value type catalog")
    var result = List[ValueTypeInfo](capacity=len(fields) // 6)
    for i in range(0, len(fields), 6):
        result.append(
            ValueTypeInfo(
                fields[i],
                fields[i + 1],
                fields[i + 2],
                fields[i + 3] == "1",
                fields[i + 4] == "1",
                fields[i + 5] == "1",
            )
        )
    return result^


@fieldwise_init
struct SchemaTypeInfo(Copyable):
    """One registered schema with its property names.

    `kind` is `typed`, `api`, `abstract` or `unapplied`.
    """

    var name: String
    var kind: String
    var properties: List[String]


def schema_types() raises UsdError -> List[SchemaTypeInfo]:
    """List all schemas of the SDK and its registered plugins, sorted by name.
    """
    var fields = _take_strings(external_call["usdm_schema_types", UInt64]())
    if len(fields) % 3:
        raise UsdError(.internal, "Invalid schema catalog")
    var result = List[SchemaTypeInfo](capacity=len(fields) // 3)
    for i in range(0, len(fields), 3):
        result.append(
            SchemaTypeInfo(
                fields[i], fields[i + 1], _nonempty_lines(fields[i + 2])
            )
        )
    return result^


@fieldwise_init
struct SchemaPropertyInfo(Copyable):
    """Property definition from the linked SDK, not an application-side table.
    """

    var name: String
    var kind: String
    var value_type: String
    var role: String
    var variability: String
    var has_fallback: Bool
    var value_supported: Bool
    var metadata_keys: List[String]


def schema_definition(name: String) raises UsdError -> List[SchemaPropertyInfo]:
    """Describe all properties of a concrete, abstract or applied API schema."""
    var n = _c_bytes(name)
    var fields = _take_strings(
        external_call["usdm_schema_property_info", UInt64](n.unsafe_ptr())
    )
    if len(fields) % 8:
        raise UsdError(.internal, "Invalid schema property catalog")
    var result = List[SchemaPropertyInfo](capacity=len(fields) // 8)
    for i in range(0, len(fields), 8):
        result.append(
            SchemaPropertyInfo(
                fields[i],
                fields[i + 1],
                fields[i + 2],
                fields[i + 3],
                fields[i + 4],
                fields[i + 5] == "1",
                fields[i + 6] == "1",
                _nonempty_lines(fields[i + 7]),
            )
        )
    return result^


def schema_fallback(
    name: String, property_name: String
) raises UsdError -> Value:
    """Return a schema attribute's registered fallback; absent values raise."""
    var n = _c_bytes(name)
    var p = _c_bytes(property_name)
    return _take_value(
        external_call["usdm_schema_fallback", UInt64](
            n.unsafe_ptr(), p.unsafe_ptr()
        )
    )
