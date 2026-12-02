# SPDX-FileCopyrightText: 2026 henlamp
# SPDX-License-Identifier: MIT
from std.sys import argv
from std.collections import MutSpan
from std.math import isfinite
from std.testing import assert_equal, assert_true
from usd_mojo import Stage
from usd_mojo.imaging import RenderSession


def main() raises:
    var stage = Stage(argv()[1])
    var session = RenderSession(stage, 96, 64)
    assert_true("instanceId" in session.available_aovs())
    session.configure_aovs(
        [
            String("color"),
            String("primId"),
            String("instanceId"),
            String("depth"),
        ]
    )
    session.render("/Camera", lighting=False)
    var segmentation = session.read_segmentation(instances=True)
    var left = Int(segmentation.labels[32 * 96 + 24])
    var right = Int(segmentation.labels[32 * 96 + 72])
    assert_true(left >= 0 and right >= 0 and left != right)
    assert_equal(segmentation.hits[left].instancer_path, "/Instances")
    assert_equal(segmentation.hits[right].instancer_path, "/Instances")
    assert_equal(segmentation.hits[left].instance_index, 0)
    assert_equal(segmentation.hits[right].instance_index, 1)
    session.render("/Ortho", lighting=False)
    assert_true(not session.calibration().perspective)
    var depth = List[Float32](length=96 * 64, fill=-99)
    session.read_metric_depth_into(MutSpan(depth))
    assert_true(abs(depth[32 * 96 + 24] - 0.0475) < 0.00001)
    assert_true(not isfinite(depth[0]))
    print("PASS instance segmentation and ID resolution")
