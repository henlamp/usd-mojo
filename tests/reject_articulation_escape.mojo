# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.collections import ImmSpan
from usd_mojo import Stage, PhysicsSnapshot, ArticulationSnapshot


def escape(
    physics: PhysicsSnapshot,
) raises -> ImmSpan[Int32, origin_of(physics)]:
    var snapshot = ArticulationSnapshot(physics, "/Robot")
    return snapshot.parents()


def main() raises:
    var stage = Stage("scene.usda")
    var physics = PhysicsSnapshot(stage)
    _ = escape(physics)
