# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.sys import argv
from std.testing import assert_equal, assert_true
from usd_mojo import (
    Stage,
    physics_inventory,
    read_collision,
    read_physics_scene,
    resolve_physics_scene,
    read_spherical_joint,
    read_distance_joint,
    read_axis_limit,
)


def main() raises:
    var stage = Stage(argv()[1])
    var inventory = physics_inventory(stage)
    assert_equal(inventory.meters_per_unit, 1)
    assert_equal(inventory.kilograms_per_unit, 1)
    assert_equal(inventory.up_axis, "Z")
    assert_equal(len(inventory.scenes), 1)
    assert_equal(len(inventory.bodies), 1)
    assert_equal(len(inventory.colliders), 2)
    assert_equal(len(inventory.joints), 1)
    assert_equal(len(inventory.other_joint_types), 0)
    var gravity = read_physics_scene(stage, inventory.scenes[0])
    assert_equal(gravity.gravity_direction.z, -1)
    assert_true(abs(gravity.gravity_magnitude - 9.81) < 0.0001)
    var collider = read_collision(stage, "/World/Box/Collider")
    assert_equal(collider.geometry_type, "Cube")
    assert_true(collider.enabled)
    assert_true(collider.material.specified)
    var instances = Stage(argv()[2])
    var compact = physics_inventory(instances)
    var expanded = physics_inventory(instances, include_instance_proxies=True)
    assert_equal(compact.meters_per_unit, 0.01)
    assert_equal(compact.kilograms_per_unit, 2)
    assert_equal(compact.up_axis, "Y")
    assert_equal(len(compact.bodies), 1)
    assert_equal(len(expanded.bodies), 2)
    assert_equal(len(expanded.colliders), 2)
    assert_equal(len(expanded.articulation_roots), 2)
    assert_equal(len(expanded.other_joint_types), 0)
    assert_equal(len(expanded.joints), 6)
    var ball = read_spherical_joint(instances, "/World/Instance/Joint")
    assert_equal(ball.axis, "Z")
    assert_equal(ball.cone_angle0, 35)
    assert_equal(ball.cone_angle1, 50)
    assert_equal(ball.frame.break_force, 123)
    assert_equal(ball.frame.body1, "/World/Instance/Link")
    var fallback = resolve_physics_scene(instances, "/DefaultGravity")
    assert_equal(fallback.gravity_direction.y, -1)
    assert_true(abs(fallback.gravity_magnitude - 980.665) < 0.0001)
    var explicit = resolve_physics_scene(instances, "/ExplicitGravity")
    assert_true(abs(explicit.gravity_direction.y + 0.6) < 1.0e-10)
    assert_true(abs(explicit.gravity_direction.z - 0.8) < 1.0e-10)
    assert_equal(explicit.gravity_magnitude, 12)
    var distance = read_distance_joint(instances, "/Robot/Distance")
    assert_equal(distance.minimum, 2)
    assert_equal(distance.maximum, 5)
    var limit = read_axis_limit(instances, "/Robot/SixAxis", "transX")
    assert_true(limit.applied)
    assert_equal(limit.low, -3)
    assert_equal(limit.high, 7)
    assert_true(
        not read_axis_limit(instances, "/Robot/SixAxis", "rotX").applied
    )
