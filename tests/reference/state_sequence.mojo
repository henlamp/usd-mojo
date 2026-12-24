# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
"""Run a script of state edits and print what the stage holds afterwards."""
from std.collections import Dict, ImmSpan
from std.sys import argv
from usd_mojo import (
    EditTarget,
    InstancedPhysics,
    Layer,
    PoseWriter,
    Stage,
    TimeCode,
)


def time_of(text: String) raises -> TimeCode:
    if text == "default":
        return .default
    return TimeCode.at(Float64(text))


def numbers(items: List[String], start: Int) raises -> List[Float64]:
    var result = List[Float64]()
    for i in range(start, len(items)):
        result.append(Float64(items[i]))
    return result^


def split(line: String) -> List[String]:
    var result = List[String]()
    for part in line.split(" "):
        result.append(String(part))
    return result^


def sequence(filename: String, script: String) raises:
    var stage = Stage(filename)
    var layers = List[Layer]()
    layers.append(Layer(stage, session=True))
    layers.append(Layer(stage))
    layers.append(Layer(layers[1].sublayers()[0]))
    var bodies = List[String]()
    var writer = List[PoseWriter]()
    for line in open(script, "r").read().split("\n"):
        var items = split(String(line))
        if items[0] == "bodies":
            for i in range(1, len(items)):
                bodies.append(items[i])
        elif items[0] == "writer":
            writer.clear()
            writer.append(PoseWriter(stage, bodies, time_of(items[1])))
        elif items[0] == "target":
            EditTarget(stage, layers[Int(items[1])]).apply(stage)
        elif items[0] == "content":
            layers[Int(items[1])].replace_content(open(items[2], "r").read())
        elif items[0] == "write":
            var values = numbers(items, 2)
            var split_at = 3 * len(bodies)
            var state = String("ok")
            try:
                writer[0].write(
                    stage,
                    ImmSpan(values)[0:split_at],
                    ImmSpan(values)[split_at : len(values)],
                    time_of(items[1]),
                )
            except _:
                state = "raised"
            print("WRITE", state)
        elif items[0] == "read":
            var line = String("READ")
            for x in stage.world_transforms(bodies, time_of(items[1])):
                line += String(" ", x)
            print(line)


def instances(filename: String, output: String) raises:
    var stage = Stage(filename)
    var rows = InstancedPhysics(stage, "/World/Many")
    var items = rows.physics.descriptors()
    var p = List[Float64]()
    var q = List[Float64]()
    for i in range(len(rows)):
        var line = String(
            "ROW ",
            items[Int(rows.descriptors()[i])].path,
            " ",
            rows.instances()[i],
            " ",
            rows.ids()[i],
            " ",
            rows.is_body()[i],
        )
        for k in range(16):
            line += String(" ", rows.transforms()[16 * i + k])
        for k in range(3):
            line += String(" ", rows.positions()[3 * i + k])
        for k in range(4):
            line += String(" ", rows.orientations()[4 * i + k])
        for k in range(3):
            line += String(" ", rows.scales()[3 * i + k])
        for k in range(3):
            line += String(" ", rows.linear_velocities()[3 * i + k])
        for k in range(3):
            line += String(" ", rows.angular_velocities()[3 * i + k])
        print(line)
        # New poses that differ per row, in Float64.
        p.append(Float64(i) * 1.5 - 2)
        p.append(Float64(i % 3))
        p.append(4)
        var turn: List[Float64] = [0.6, 0, 0.8, 0] if i % 2 else [
            0.5,
            -0.5,
            0.5,
            0.5,
        ]
        for x in turn:
            q.append(x)
    try:
        rows.write(stage, ImmSpan(p), ImmSpan(q), TimeCode.at(3))
        stage.export(output)
        print("WRITTEN")
    except e:
        print("REFUSED", e)


def main() raises:
    var mode = String(argv()[1])
    if mode == "sequence":
        sequence(String(argv()[2]), String(argv()[3]))
    else:
        instances(String(argv()[2]), String(argv()[3]))
