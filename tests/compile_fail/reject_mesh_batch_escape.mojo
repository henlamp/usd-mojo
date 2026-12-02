# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.collections import ImmSpan
from usd_mojo import Stage, MeshBatch


def escape(stage: Stage) raises -> ImmSpan[Float32, origin_of(stage)]:
    var snapshot = MeshBatch(stage)
    return snapshot.points()


def main() raises:
    var stage = Stage("scene.usda")
    _ = escape(stage)
