#!/usr/bin/env python3
"""Write ios/PartRunUITests/cart.prm, the made-up cart the model checks and UI tests use.

Run with the CLI importable: PYTHONPATH=cli/src python tools/make-model-fixture.py
"""
import math
import struct
import tempfile
from pathlib import Path

from partrun import bundle

ROOT = Path(__file__).resolve().parent.parent


def write(path, triangles):
    body = b"".join(struct.pack("<12fH", 0, 0, 0, *(v for p in t for v in p), 0) for t in triangles)
    path.write_bytes(bytes(80) + struct.pack("<I", len(triangles)) + body)


def prism(outline, height, base=0):
    """An outline in XY, counterclockwise and convex from its first point, raised along Z."""
    low, high = [(x, y, base) for x, y in outline], [(x, y, base + height) for x, y in outline]
    n, out = len(outline), []
    for i in range(n):
        j = (i + 1) % n
        out += [(low[i], low[j], high[j]), (low[i], high[j], high[i])]
    for i in range(1, n - 1):
        out += [(high[0], high[i], high[i + 1]), (low[0], low[i + 1], low[i])]
    return out


def box(x, y, z):
    return prism([(-x / 2, -y / 2), (x / 2, -y / 2), (x / 2, y / 2), (-x / 2, y / 2)], z)


def disc(radius, width, sides=48):
    ring = [(radius * math.cos(2 * math.pi * i / sides), radius * math.sin(2 * math.pi * i / sides)) for i in range(sides)]
    return prism(ring, width, -width / 2)


with tempfile.TemporaryDirectory() as folder:
    folder = Path(folder)
    # The bracket is a wedge, so its mirrored copy is a different shape.
    for name, triangles in {"Deck": box(160, 80, 8), "Cover": box(110, 60, 45), "Battery": box(60, 30, 20),
                            "Wheel": disc(25, 14), "Axle": disc(3, 110),
                            "Bracket": prism([(0, 0), (30, 0), (0, 18)], 10)}.items():
        write(folder / f"{name}.stl", triangles)
    parts = [
        dict(mesh="Deck.stl", part="Cart-Deck", translate=[0, 0, 25]),
        dict(mesh="Cover.stl", part="Cart-Cover", translate=[0, 0, 33], shell=True, explode=[0, 0, 90]),
        dict(mesh="Battery.stl", name="Battery pack", kind="reference", translate=[0, 0, 33], explode=[0, 0, 40]),
        *(dict(mesh="Axle.stl", part="ROD-6", kind="bought", rotate=[90, 0, 0], translate=[x, 0, 20], explode=[0, 0, -40])
          for x in (-50, 50)),
        *(dict(mesh="Wheel.stl", part="Cart-Wheel", rotate=[90, 0, 0], translate=[x, y, 20], explode=[0, y, 0])
          for y in (-50, 50) for x in (-50, 50)),
        dict(mesh="Bracket.stl", part="Cart-Bracket", translate=[60, 5, 33], explode=[60, 0, 0]),
        dict(mesh="Bracket.stl", part="Cart-Bracket", explode=[60, 0, 0],
             transform=[1, 0, 0, 60, 0, -1, 0, -5, 0, 0, 1, 33]),
    ]
    data, summary = bundle.pack({"instances": parts}, folder)
(ROOT / "ios/PartRunUITests/cart.prm").write_bytes(data)
print(summary)
