# SPDX-License-Identifier: MIT
"""SHA-256 for native package integrity checks (FIPS 180-4)."""
from std.collections import Array, ImmSpan


def rotr(value: UInt32, bits: Int) -> UInt32:
    return (value >> UInt32(bits)) | (value << UInt32(32 - bits))


def sha256(data: ImmSpan[UInt8, _]) -> String:
    var constants: Array[UInt32, 64] = [
        0x428A2F98,
        0x71374491,
        0xB5C0FBCF,
        0xE9B5DBA5,
        0x3956C25B,
        0x59F111F1,
        0x923F82A4,
        0xAB1C5ED5,
        0xD807AA98,
        0x12835B01,
        0x243185BE,
        0x550C7DC3,
        0x72BE5D74,
        0x80DEB1FE,
        0x9BDC06A7,
        0xC19BF174,
        0xE49B69C1,
        0xEFBE4786,
        0x0FC19DC6,
        0x240CA1CC,
        0x2DE92C6F,
        0x4A7484AA,
        0x5CB0A9DC,
        0x76F988DA,
        0x983E5152,
        0xA831C66D,
        0xB00327C8,
        0xBF597FC7,
        0xC6E00BF3,
        0xD5A79147,
        0x06CA6351,
        0x14292967,
        0x27B70A85,
        0x2E1B2138,
        0x4D2C6DFC,
        0x53380D13,
        0x650A7354,
        0x766A0ABB,
        0x81C2C92E,
        0x92722C85,
        0xA2BFE8A1,
        0xA81A664B,
        0xC24B8B70,
        0xC76C51A3,
        0xD192E819,
        0xD6990624,
        0xF40E3585,
        0x106AA070,
        0x19A4C116,
        0x1E376C08,
        0x2748774C,
        0x34B0BCB5,
        0x391C0CB3,
        0x4ED8AA4A,
        0x5B9CCA4F,
        0x682E6FF3,
        0x748F82EE,
        0x78A5636F,
        0x84C87814,
        0x8CC70208,
        0x90BEFFFA,
        0xA4506CEB,
        0xBEF9A3F7,
        0xC67178F2,
    ]
    var state: Array[UInt32, 8] = [
        0x6A09E667,
        0xBB67AE85,
        0x3C6EF372,
        0xA54FF53A,
        0x510E527F,
        0x9B05688C,
        0x1F83D9AB,
        0x5BE0CD19,
    ]
    var size = len(data)
    var padded = ((size + 72) // 64) * 64
    var bit_length = UInt64(size) * UInt64(8)
    for offset in range(0, padded, 64):
        var words = Array[UInt32, 64](fill=0)
        for i in range(16):
            for byte_index in range(4):
                var index = offset + 4 * i + byte_index
                var value = UInt32(0)
                if index < size:
                    value = UInt32(data[index])
                elif index == size:
                    value = 0x80
                elif index >= padded - 8:
                    value = UInt32(
                        (bit_length >> UInt64(8 * (padded - 1 - index))) & 255
                    )
                words[i] = (words[i] << UInt32(8)) | value
        for i in range(16, 64):
            var x = words[i - 15]
            var y = words[i - 2]
            var s0 = rotr(x, 7) ^ rotr(x, 18) ^ (x >> UInt32(3))
            var s1 = rotr(y, 17) ^ rotr(y, 19) ^ (y >> UInt32(10))
            words[i] = words[i - 16] + s0 + words[i - 7] + s1
        var a = state[0]
        var b = state[1]
        var c = state[2]
        var d = state[3]
        var e = state[4]
        var f = state[5]
        var g = state[6]
        var h = state[7]
        for i in range(64):
            var s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            var choice = (e & f) ^ ((~e) & g)
            var t1 = h + s1 + choice + constants[i] + words[i]
            var s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            var majority = (a & b) ^ (a & c) ^ (b & c)
            var t2 = s0 + majority
            h = g
            g = f
            f = e
            e = d + t1
            d = c
            c = b
            b = a
            a = t1 + t2
        var round_state: Array[UInt32, 8] = [a, b, c, d, e, f, g, h]
        for i in range(8):
            state[i] += round_state[i]
    var digest = String()
    var digits = String("0123456789abcdef")
    for word in state:
        for shift in range(28, -1, -4):
            var index = Int((word >> UInt32(shift)) & 15)
            digest += String(digits[byte = index : index + 1])
    return digest^


def sha256_file(path: String) raises -> String:
    with open(path, "r") as stream:
        var bytes = stream.read_bytes()
        return sha256(ImmSpan(bytes))
