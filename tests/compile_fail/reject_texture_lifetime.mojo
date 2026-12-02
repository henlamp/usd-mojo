from usd_mojo import Stage
from usd_mojo.imaging import RenderSession, RenderTextureView


def invalid(stage: Stage) raises -> RenderTextureView[origin_of(stage)]:
    var session = RenderSession(stage, 32, 32)
    return session.texture_view("color")


def main() raises:
    var stage = Stage("scene.usda")
    _ = invalid(stage)
