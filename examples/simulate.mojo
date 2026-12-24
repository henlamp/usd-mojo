# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Let the bodies of a scene fall to the ground and record this in a new layer.

Replace `step` by a real solver. Everything around it stays: read the parsed scene
once, step on plain arrays, and write poses and velocities per frame. The scene
file is not modified; the recording is a layer on top of it.

Usage: simulate SCENE RECORDING [FRAMES]
"""
from std.collections import ImmSpan
from std.sys import argv
from usd_mojo import (
    ColumnWriter,
    Layer,
    Metadata,
    PhysicsSnapshot,
    PoseWriter,
    Stage,
    TimeCode,
    Value,
    physics_inventory,
    resolve_physics_scene,
    set_metadata,
)


struct Bodies(Movable):
    """State of all rigid bodies as packed arrays, in stage units."""

    var paths: List[String]
    var positions: List[Float64]
    var orientations: List[Float64]
    var velocities: List[Float32]

    def __init__(out self, physics: PhysicsSnapshot) raises:
        self.paths = []
        self.positions = []
        self.orientations = []
        self.velocities = []
        var items = physics.descriptors()
        for i in range(len(items)):
            if items[i].kind != "RigidBody" or not items[i].valid:
                continue
            self.paths.append(items[i].path)
            for x in physics.value(i, "position").numbers:
                self.positions.append(x)
            for x in physics.value(i, "orientation").numbers:
                self.orientations.append(x)
            for x in physics.value(i, "linearVelocity").numbers:
                self.velocities.append(Float32(x))


def step(
    mut bodies: Bodies, gravity: List[Float64], ground: Float64, dt: Float64
):
    """Semi-implicit Euler; a body stops at the height `ground`."""
    for i in range(len(bodies.paths)):
        for axis in range(3):
            var k = 3 * i + axis
            bodies.velocities[k] += Float32(gravity[axis] * dt)
            bodies.positions[k] += Float64(bodies.velocities[k]) * dt
        if bodies.positions[3 * i + 2] <= ground:
            bodies.positions[3 * i + 2] = ground
            bodies.velocities[3 * i + 2] = 0


def main() raises:
    var arguments = argv()
    var scene = String(arguments[1])
    var recording = String(arguments[2])
    var frames = Int(String(arguments[3])) if len(arguments) > 3 else 120

    var source = Stage(scene)
    var rate = Float64(60)
    # A layer over the scene. Units and axis do not come from sublayers.
    var record = Layer(recording, create=True)
    record.set_sublayers([Layer(source).real_path()])
    record.save()
    var stage = Stage(recording)
    var units = physics_inventory(source)
    set_metadata(
        stage, "upAxis", Metadata(Value.text("token", [units.up_axis]))
    )
    set_metadata(
        stage,
        "metersPerUnit",
        Metadata(Value.floating("double", [units.meters_per_unit])),
    )
    set_metadata(
        stage,
        "kilogramsPerUnit",
        Metadata(Value.floating("double", [units.kilograms_per_unit])),
    )
    stage.set_time_range(0, Float64(frames), rate, rate)

    var physics = PhysicsSnapshot(stage, check_issues=True)
    for issue in physics.issues():
        print(issue.severity, issue.path, issue.message)
    var gravity: List[Float64] = [0, 0, 0]
    var scenes = units.scenes.copy()
    if len(scenes):
        var resolved = resolve_physics_scene(stage, scenes[0])
        gravity = [
            resolved.gravity_direction.x * resolved.gravity_magnitude,
            resolved.gravity_direction.y * resolved.gravity_magnitude,
            resolved.gravity_direction.z * resolved.gravity_magnitude,
        ]
    var bodies = Bodies(physics)
    var poses = PoseWriter(stage, bodies.paths)
    var speeds = ColumnWriter(
        stage, bodies.paths, "physics:velocity", "vector3f"
    )
    for frame in range(frames + 1):
        if frame:
            step(bodies, gravity, 0.1 / units.meters_per_unit, 1 / rate)
        var time = TimeCode.at(Float64(frame))
        poses.write(
            stage, ImmSpan(bodies.positions), ImmSpan(bodies.orientations), time
        )
        speeds.write(stage, ImmSpan(bodies.velocities), time)
    stage.save()
    print("Recorded", len(bodies.paths), "bodies in", frames, "steps")
