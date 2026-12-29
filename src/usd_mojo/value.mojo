# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Owned USD values with exact integer storage and explicit USD type identity.

Floating vectors/matrices are component-major per element; matrices are row-major
and quaternions use (real, x, y, z). Assets retain authored asset paths. Float16
and Float32 values are rounded by the SDK, not stored as borrowed pointers.
"""
from .errors import UsdError


struct Value(Copyable):
    """Own one USD value of any supported type.

    `type_name` decides which list holds the components: `numbers` for floating
    point, `integers` for signed, `unsigned_integers` for unsigned integers and
    bool, and `texts` for strings, tokens and asset paths. Use the `as_` methods
    for one element.
    """

    var type_name: String
    var numbers: List[Float64]
    var integers: List[Int64]
    var unsigned_integers: List[UInt64]
    var texts: List[String]

    def __init__(out self, var type_name: String):
        self.type_name = type_name^
        self.numbers = List[Float64]()
        self.integers = List[Int64]()
        self.unsigned_integers = List[UInt64]()
        self.texts = List[String]()

    @staticmethod
    def floating(var type_name: String, var values: List[Float64]) -> Self:
        """Create a half, float, double or timecode value, also as vector or
        array.
        """
        var result = Self(type_name^)
        result.numbers = values^
        return result^

    @staticmethod
    def signed(var type_name: String, var values: List[Int64]) -> Self:
        """Create an `int` or `int64` value, also as vector or array."""
        var result = Self(type_name^)
        result.integers = values^
        return result^

    @staticmethod
    def unsigned(var type_name: String, var values: List[UInt64]) -> Self:
        """Create an unsigned or bool value; bools are 0 or 1."""
        var result = Self(type_name^)
        result.unsigned_integers = values^
        return result^

    @staticmethod
    def text(var type_name: String, var values: List[String]) -> Self:
        """Create a string, token, asset or path expression value."""
        var result = Self(type_name^)
        result.texts = values^
        return result^

    def _is_scalar(self, count: Int) -> Bool:
        return count == 1 and not self.type_name.endswith("[]")

    def _mismatch(self, expected: String) -> UsdError:
        return UsdError(
            .type_mismatch,
            String("Expected one ", expected, ", found type ", self.type_name),
        )

    def as_bool(self) raises UsdError -> Bool:
        """Return a single `bool`; numbers are not converted."""
        if self.type_name != "bool" or len(self.unsigned_integers) != 1:
            raise self._mismatch("bool")
        return self.unsigned_integers[0] != 0

    def as_int(self) raises UsdError -> Int:
        """Return a single signed or unsigned integer that fits into `Int`."""
        if self._is_scalar(len(self.integers)):
            return Int(self.integers[0])
        if self.type_name == "bool" or not self._is_scalar(
            len(self.unsigned_integers)
        ):
            raise self._mismatch("integer")
        if self.unsigned_integers[0] > UInt64(Int64.max):
            raise UsdError(
                .invalid_data, "Unsigned integer does not fit into Int"
            )
        return Int(self.unsigned_integers[0])

    def as_float(self) raises UsdError -> Float64:
        """Return a single `half`, `float`, `double` or `timecode`.

        Integers are not converted; vectors and arrays stay in `numbers`.
        """
        if not self._is_scalar(len(self.numbers)):
            raise self._mismatch("floating-point number")
        return self.numbers[0]

    def as_string(self) raises UsdError -> String:
        """Return a single text such as `string`, `token` or `asset`."""
        if not self._is_scalar(len(self.texts)):
            raise self._mismatch("text")
        return self.texts[0].copy()
