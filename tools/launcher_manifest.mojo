# SPDX-License-Identifier: MIT
"""Strict reader for the package's flat JSON metadata and file hash map."""
from std.collections import Dict, ImmSpan, List


struct Manifest(Movable):
    var fields: Dict[String, String]
    var files: Dict[String, String]

    def __init__(out self):
        self.fields = Dict[String, String]()
        self.files = Dict[String, String]()

    def field(self, key: String, kind: String) raises -> String:
        if key not in self.fields or not self.fields[key].startswith(kind):
            raise Error("Invalid or missing manifest field: " + key)
        return String(self.fields[key][byte=1:])

    def optional_string(self, key: String) raises -> String:
        if key not in self.fields or self.fields[key] == "null":
            return ""
        return self.field(key, "s")

    def flag(self, key: String) raises -> Bool:
        if key not in self.fields:
            return False
        var value = self.field(key, "b")
        if value != "true" and value != "false":
            raise Error("Invalid manifest flag: " + key)
        return value == "true"


def hex_value(byte: UInt8) raises -> Int:
    if byte >= 48 and byte <= 57:
        return Int(byte) - 48
    if byte >= 65 and byte <= 70:
        return Int(byte) - 55
    if byte >= 97 and byte <= 102:
        return Int(byte) - 87
    raise Error("Invalid JSON Unicode escape")


def append_codepoint(mut result: List[UInt8], point: Int):
    if point < 0x80:
        result.append(UInt8(point))
    elif point < 0x800:
        result.append(UInt8(0xC0 | (point >> 6)))
        result.append(UInt8(0x80 | (point & 63)))
    elif point < 0x10000:
        result.append(UInt8(0xE0 | (point >> 12)))
        result.append(UInt8(0x80 | ((point >> 6) & 63)))
        result.append(UInt8(0x80 | (point & 63)))
    else:
        result.append(UInt8(0xF0 | (point >> 18)))
        result.append(UInt8(0x80 | ((point >> 12) & 63)))
        result.append(UInt8(0x80 | ((point >> 6) & 63)))
        result.append(UInt8(0x80 | (point & 63)))


struct Reader(Movable):
    var data: List[UInt8]
    var pos: Int

    def __init__(out self, var data: List[UInt8]):
        self.data = data^
        self.pos = 0

    def whitespace(mut self):
        while self.pos < len(self.data):
            var value = self.data[self.pos]
            if value != 32 and value != 9 and value != 10 and value != 13:
                break
            self.pos += 1

    def take(mut self) raises -> UInt8:
        if self.pos >= len(self.data):
            raise Error("Unexpected end of package manifest")
        var value = self.data[self.pos]
        self.pos += 1
        return value

    def expect(mut self, token: UInt8) raises:
        self.whitespace()
        if self.take() != token:
            raise Error("Invalid package manifest JSON")

    def consume(mut self, token: UInt8) -> Bool:
        self.whitespace()
        if self.pos < len(self.data) and self.data[self.pos] == token:
            self.pos += 1
            return True
        return False

    def quad(mut self) raises -> Int:
        var point = 0
        for _ in range(4):
            point = point * 16 + hex_value(self.take())
        return point

    def string(mut self) raises -> String:
        self.expect(34)
        var result = List[UInt8]()
        while True:
            var value = self.take()
            if value == 34:
                return String(from_utf8=ImmSpan(result))
            if value < 32:
                raise Error("Unescaped control character in manifest")
            if value != 92:
                result.append(value)
                continue
            var escaped = self.take()
            if escaped == 34 or escaped == 92 or escaped == 47:
                result.append(escaped)
            elif escaped == 98:
                result.append(8)
            elif escaped == 102:
                result.append(12)
            elif escaped == 110:
                result.append(10)
            elif escaped == 114:
                result.append(13)
            elif escaped == 116:
                result.append(9)
            elif escaped == 117:
                var point = self.quad()
                if point >= 0xD800 and point <= 0xDBFF:
                    if self.take() != 92 or self.take() != 117:
                        raise Error("Missing JSON surrogate pair")
                    var low = self.quad()
                    if low < 0xDC00 or low > 0xDFFF:
                        raise Error("Invalid JSON surrogate pair")
                    point = 0x10000 + (point - 0xD800) * 1024 + low - 0xDC00
                elif point >= 0xDC00 and point <= 0xDFFF:
                    raise Error("Unexpected JSON low surrogate")
                append_codepoint(result, point)
            else:
                raise Error("Invalid JSON escape")

    def keyword(mut self, value: String) raises:
        for byte in value.as_bytes():
            if self.take() != byte:
                raise Error("Invalid JSON literal")

    def atom(mut self) raises -> String:
        self.whitespace()
        if self.pos >= len(self.data):
            raise Error("Unexpected end of package manifest")
        var value = self.data[self.pos]
        if value == 34:
            return "s" + self.string()
        if value == 116:
            self.keyword("true")
            return "btrue"
        if value == 102:
            self.keyword("false")
            return "bfalse"
        if value == 110:
            self.keyword("null")
            return "null"
        var start = self.pos
        while (
            self.pos < len(self.data)
            and self.data[self.pos] >= 48
            and self.data[self.pos] <= 57
        ):
            self.pos += 1
        if self.pos == start or (
            self.pos > start + 1 and self.data[start] == 48
        ):
            raise Error("Expected a manifest primitive")
        return "n" + String(from_utf8=ImmSpan(self.data)[start : self.pos])

    def hashes(mut self) raises -> Dict[String, String]:
        var result = Dict[String, String]()
        self.expect(123)
        if self.consume(125):
            raise Error("Empty package hash manifest")
        while True:
            var name = self.string()
            self.expect(58)
            if name in result:
                raise Error("Duplicate package file: " + name)
            result[name] = self.string()
            if self.consume(125):
                return result^
            self.expect(44)


def read_manifest(path: String) raises -> Manifest:
    var reader: Reader
    with open(path, "r") as stream:
        reader = Reader(stream.read_bytes())
    var result = Manifest()
    reader.expect(123)
    while True:
        var name = reader.string()
        reader.expect(58)
        if name in result.fields:
            raise Error("Duplicate manifest field: " + name)
        if name == "files_sha256":
            result.files = reader.hashes()
            result.fields[name] = "hashes"
        else:
            result.fields[name] = reader.atom()
        if reader.consume(125):
            break
        reader.expect(44)
    reader.whitespace()
    if reader.pos != len(reader.data) or "files_sha256" not in result.fields:
        raise Error("Incomplete package manifest")
    return result^
