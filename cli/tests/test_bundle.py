import json
import math
import struct
from array import array

import pytest

from partrun.api import Problem
from partrun.bundle import manifest, meshes, pack, read_stl, stl, transform

# A unit cube's top face as two triangles, plus one that collapses to a line.
TOP = [(0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 0, 1), (1, 1, 1), (0, 1, 1), (0, 0, 0), (0, 0, 0), (1, 0, 0)]


def binary(path, vertices):
    count = len(vertices) // 3
    body = b"".join(struct.pack("<3f", 0, 0, 1) + b"".join(struct.pack("<3f", *v) for v in vertices[i * 3:i * 3 + 3])
                    + b"\0\0" for i in range(count))
    path.write_bytes(b"\0" * 80 + struct.pack("<I", count) + body)


def ascii_stl(path, vertices):
    facets = "".join("facet normal 0 0 1\n outer loop\n" + "".join(f"  vertex {x} {y} {z}\n" for x, y, z in vertices[i:i + 3])
                     + " endloop\nendfacet\n" for i in range(0, len(vertices), 3))
    path.write_text(f"solid top\n{facets}endsolid top\n")


def decode(data, mesh):
    head = struct.unpack_from("<I", data, 4)[0]
    body = data[8 + head:]
    positions = array("h")
    positions.frombytes(body[mesh["positions"]:mesh["positions"] + mesh["vertices"] * 6])
    indices = array("H" if mesh["indexSize"] == 2 else "I")
    indices.frombytes(body[mesh["indices"]:mesh["indices"] + mesh["triangles"] * 3 * mesh["indexSize"]])
    points = [tuple(mesh["origin"][a] + positions[i * 3 + a] * mesh["scale"][a] for a in range(3))
              for i in range(mesh["vertices"])]
    return points, list(indices)


def test_binary_and_ascii_weld_to_the_same_mesh(tmp_path):
    binary(tmp_path / "top.stl", TOP)
    ascii_stl(tmp_path / "plain.stl", TOP)
    data, summary = pack({"instances": [{"mesh": "top.stl", "part": "Mini5-Top"}, {"mesh": "plain.stl"}]}, tmp_path)
    assert summary == {"meshes": 2, "instances": 2, "triangles": 4, "bytes": len(data)}
    found = manifest(data)
    for mesh in found["meshes"]:
        points, indices = decode(data, mesh)
        assert mesh["vertices"] == 4 and len(indices) == 6
        corners = {tuple(round(v, 3) for v in points[i]) for i in indices}
        assert corners == {(0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1)}
    assert found["instances"][0]["part"] == "Mini5-Top" and found["instances"][1]["kind"] == "printed"


def test_copies_share_one_mesh_and_carry_placement(tmp_path):
    binary(tmp_path / "paw.stl", TOP)
    data, summary = pack({"instances": [
        {"mesh": "paw.stl", "name": "Paw FL", "translate": [10, 20, 0], "rotate": [0, 0, 90], "explode": [5, 5, 0]},
        {"mesh": "paw.stl", "name": "Paw FR", "transform": [1, 0, 0, 1, 0, 1, 0, 2, 0, 0, 1, 3], "shell": True},
    ]}, tmp_path)
    found = manifest(data)
    assert summary["meshes"] == 1 and [i["mesh"] for i in found["instances"]] == ["paw", "paw"]
    first, second = found["instances"]
    # 90 degrees about Z: X goes to Y.
    assert [round(v, 6) for v in first["transform"]] == [0, -1, 0, 10, 1, 0, 0, 20, 0, 0, 1, 0]
    assert first["explode"] == [5, 5, 0] and second["shell"] and second["transform"][3] == 1


def test_layout_is_aligned_and_checked(tmp_path):
    binary(tmp_path / "top.stl", TOP)
    data, _ = pack({"instances": [{"mesh": "top.stl"}]}, tmp_path)
    head = struct.unpack_from("<I", data, 4)[0]
    assert (8 + head) % 4 == 0 and json.loads(data[8:8 + head])["format"] == 1
    mesh = manifest(data)["meshes"][0]
    assert mesh["positions"] % 4 == 0 and mesh["indices"] % 4 == 0
    with pytest.raises(Problem):
        manifest(data[:-4])
    with pytest.raises(Problem):
        manifest(b"STL!" + data[4:])


def test_bad_input_is_explained(tmp_path):
    (tmp_path / "junk.stl").write_text("not a mesh")
    with pytest.raises(Problem, match="isn't an STL"):
        pack({"instances": [{"mesh": "junk.stl"}]}, tmp_path)
    binary(tmp_path / "top.stl", TOP)
    with pytest.raises(Problem, match="kind"):
        pack({"instances": [{"mesh": "top.stl", "kind": "glued"}]}, tmp_path)
    with pytest.raises(Problem, match="12 numbers"):
        transform({"mesh": "x", "transform": [1, 2]})
    assert all(math.isfinite(v) for v in transform({"mesh": "x", "rotate": [30, 45, 60]}))


def test_a_mesh_comes_back_out_as_stl(tmp_path):
    binary(tmp_path / "Top.stl", TOP[:6])
    data, _ = pack({"instances": [{"mesh": "Top.stl", "part": "Mini-Top", "translate": [5, 0, 0]}]}, tmp_path)
    assert meshes(data) == [{"mesh": "Top", "size_mm": [1, 1, 0], "triangles": 2, "parts": ["Mini-Top"]}]
    (tmp_path / "copy.stl").write_bytes(stl(data, "top"))
    before, after = read_stl(tmp_path / "Top.stl"), read_stl(tmp_path / "copy.stl")
    assert len(before) == len(after) and max(abs(a - b) for a, b in zip(before, after)) < 0.001
    with pytest.raises(Problem, match="It has: Top"):
        stl(data, "Lid")
