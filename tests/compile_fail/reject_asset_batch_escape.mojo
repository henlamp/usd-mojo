# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.collections import ImmSpan
from usd_mojo import Stage, AssetBatch


def escape(stage: Stage) raises -> ImmSpan[UInt8, origin_of(stage)]:
    var batch = AssetBatch(stage, [String("scene.usda")])
    return batch.bytes(0)


def main() raises:
    var stage = Stage("scene.usda")
    _ = escape(stage)
