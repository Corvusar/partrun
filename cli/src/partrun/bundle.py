"""Model bundles: a project's meshes, welded and quantised, with where each copy sits.

Layout: b"PRM1", the manifest's length as a little-endian u32, the manifest as UTF-8 JSON,
zero padding to a multiple of 4, then the data. Offsets in the manifest count from the start
of the data. Positions are int16 triples: origin + value * scale, in millimetres, Z up.
Indices are u16 when a mesh has under 65,536 vertices and u32 otherwise.
"""
import json
import math
import struct
from array import array
from pathlib import Path

from partrun.api import Problem

MAGIC = b"PRM1"
KINDS = ("printed", "bought", "reference")
LIMIT = 16 * 1024 * 1024


def read_stl(path):
    """Triangles as a flat list of floats, nine per triangle. Binary or ASCII."""
    data = Path(path).read_bytes()
    if len(data) >= 84:
        count = struct.unpack_from("<I", data, 80)[0]
        if 84 + count * 50 == len(data):
            out = array("f")
            for i in range(count):
                out.extend(struct.unpack_from("<9f", data, 84 + i * 50 + 12))
            return out
    text = data.decode("ascii", "replace")
    if not text.lstrip().startswith("solid"):
        raise Problem(f"{path} isn't an STL file.", "invalid_file")
    out = array("f")
    for line in text.splitlines():
        words = line.split()
        if words[:1] == ["vertex"] and len(words) == 4:
            out.extend(float(w) for w in words[1:])
    if not out or len(out) % 9:
        raise Problem(f"{path} has no complete triangles.", "invalid_file")
    return out


def weld(triangles):
    """Shared vertices and their indices, after quantising each axis to 16 bits over the mesh's box."""
    lows = [min(triangles[axis::3]) for axis in range(3)]
    highs = [max(triangles[axis::3]) for axis in range(3)]
    origin = [(lo + hi) / 2 for lo, hi in zip(lows, highs)]
    scale = [max((hi - lo) / 65534, 1e-6) for lo, hi in zip(lows, highs)]
    seen, positions, indices = {}, array("h"), array("I")
    for i in range(0, len(triangles), 3):
        key = tuple(max(-32767, min(32767, round((triangles[i + a] - origin[a]) / scale[a]))) for a in range(3))
        index = seen.get(key)
        if index is None:
            index = seen[key] = len(positions) // 3
            positions.extend(key)
        indices.append(index)
    # Drop triangles that quantising collapsed to a line or a point, then the vertices only they used.
    kept, used, compact, renumbered = array("I"), {}, array("h"), array("I")
    for i in range(0, len(indices), 3):
        a, b, c = indices[i:i + 3]
        if a != b and b != c and a != c:
            kept.extend((a, b, c))
    for index in kept:
        if index not in used:
            used[index] = len(compact) // 3
            compact.extend(positions[index * 3:index * 3 + 3])
        renumbered.append(used[index])
    return origin, scale, compact, renumbered, [lows[0], highs[0], lows[1], highs[1], lows[2], highs[2]]


def transform(item):
    """A 3x4 row-major matrix from `transform`, or from `rotate` (degrees about X, then Y, then Z) and `translate`."""
    if "transform" in item:
        values = [float(v) for v in item["transform"]]
        if len(values) != 12 or not all(math.isfinite(v) for v in values):
            raise Problem(f"{item.get('name', item['mesh'])}: transform needs 12 numbers.", "invalid_file")
        return values
    rx, ry, rz = (math.radians(float(v)) for v in item.get("rotate", (0, 0, 0)))
    tx, ty, tz = (float(v) for v in item.get("translate", (0, 0, 0)))

    def multiply(a, b):
        return [[sum(a[i][k] * b[k][j] for k in range(3)) for j in range(3)] for i in range(3)]

    x = [[1, 0, 0], [0, math.cos(rx), -math.sin(rx)], [0, math.sin(rx), math.cos(rx)]]
    y = [[math.cos(ry), 0, math.sin(ry)], [0, 1, 0], [-math.sin(ry), 0, math.cos(ry)]]
    z = [[math.cos(rz), -math.sin(rz), 0], [math.sin(rz), math.cos(rz), 0], [0, 0, 1]]
    r = multiply(z, multiply(y, x))
    return [round(v, 9) for row, t in zip(r, (tx, ty, tz)) for v in (*row, t)]


def pack(assembly, base=Path(".")):
    """Bundle bytes and a summary. `assembly` lists instances, each naming an STL as its mesh."""
    instances = assembly.get("instances")
    if not isinstance(instances, list) or not instances:
        raise Problem("The assembly needs a list of instances, each with a mesh.", "invalid_file")
    meshes, blobs, offset, placed = {}, [], 0, []
    for item in instances:
        if not isinstance(item, dict) or not isinstance(item.get("mesh"), str):
            raise Problem("Each instance needs a mesh: the path of its STL.", "invalid_file")
        path = item["mesh"]
        name = item.get("meshName") or Path(path).stem
        if name not in meshes:
            origin, scale, positions, indices, box = weld(read_stl(base / path))
            wide = len(positions) // 3 > 65535
            raw_positions = positions.tobytes()
            raw_indices = (indices if wide else array("H", indices)).tobytes()
            entry = {"name": name, "vertices": len(positions) // 3, "triangles": len(indices) // 3,
                     "origin": [round(v, 6) for v in origin], "scale": [float(f"{v:.9g}") for v in scale],
                     "box": [round(v, 4) for v in box], "positions": offset, "indexSize": 4 if wide else 2}
            for blob in (raw_positions, raw_indices):
                blobs.append(blob + bytes(-len(blob) % 4))
                offset += len(blobs[-1])
            entry["indices"] = entry["positions"] + len(blobs[-2])
            meshes[name] = entry
        kind = item.get("kind", "printed")
        if kind not in KINDS:
            raise Problem(f"{name}: kind is printed, bought or reference.", "invalid_file")
        explode = [float(v) for v in item.get("explode", (0, 0, 0))]
        placed.append({"mesh": name, "name": str(item.get("name") or name)[:100], "kind": kind,
                       "part": item.get("part"), "shell": bool(item.get("shell", False)),
                       "transform": transform(item), "explode": explode})
    manifest = {"format": 1, "units": "mm", "up": "z", "meshes": list(meshes.values()), "instances": placed}
    head = json.dumps(manifest, separators=(",", ":")).encode()
    head += b" " * (-(8 + len(head)) % 4)
    data = MAGIC + struct.pack("<I", len(head)) + head + b"".join(blobs)
    if len(data) > LIMIT:
        raise Problem(f"The bundle is {len(data) / 1e6:.1f} MB, over the 16 MB limit. Simplify the meshes first.",
                      "too_large")
    return data, {"meshes": len(meshes), "instances": len(placed),
                  "triangles": sum(m["triangles"] for m in meshes.values()), "bytes": len(data)}


def manifest(data):
    """The manifest of a bundle, after checking every offset stays inside it."""
    if data[:4] != MAGIC or len(data) < 8:
        raise Problem("This isn't a PartRun model bundle.", "invalid_file")
    length = struct.unpack_from("<I", data, 4)[0]
    start = 8 + length + (-(8 + length) % 4)
    if start > len(data):
        raise Problem("The bundle is cut short.", "invalid_file")
    result = json.loads(data[8:8 + length])
    size = len(data) - start
    for mesh in result["meshes"]:
        if mesh["positions"] + mesh["vertices"] * 6 > size or mesh["indices"] + mesh["triangles"] * 3 * mesh["indexSize"] > size:
            raise Problem(f"Mesh {mesh['name']} runs past the end of the bundle.", "invalid_file")
    return result


def meshes(data):
    """What a bundle holds: each mesh with its size in millimetres and the part numbers it is used for."""
    found = manifest(data)
    parts = {}
    for item in found["instances"]:
        if item.get("part"):
            parts.setdefault(item["mesh"], set()).add(item["part"])
    return [{"mesh": m["name"], "size_mm": [round(m["box"][a + 1] - m["box"][a], 2) for a in (0, 2, 4)],
             "triangles": m["triangles"], "parts": sorted(parts.get(m["name"], ()))} for m in found["meshes"]]


def stl(data, name):
    """One mesh of a bundle as binary STL, in the coordinates it was packed from."""
    mesh = next((m for m in manifest(data)["meshes"] if m["name"].casefold() == name.casefold()), None)
    if mesh is None:
        known = ", ".join(m["name"] for m in manifest(data)["meshes"])
        raise Problem(f"This model has no mesh named {name}. It has: {known}", "unknown_mesh")
    length = struct.unpack_from("<I", data, 4)[0]
    start = 8 + length + (-(8 + length) % 4)
    raw = struct.unpack_from(f"<{mesh['vertices'] * 3}h", data, start + mesh["positions"])
    corners = struct.unpack_from(f"<{mesh['triangles'] * 3}{'I' if mesh['indexSize'] == 4 else 'H'}", data,
                                 start + mesh["indices"])
    points = [tuple(mesh["origin"][a] + raw[i + a] * mesh["scale"][a] for a in range(3)) for i in range(0, len(raw), 3)]
    out = bytearray(b"PartRun".ljust(80, b"\0") + struct.pack("<I", mesh["triangles"]))
    for i in range(0, len(corners), 3):
        a, b, c = (points[j] for j in corners[i:i + 3])
        u, v = [b[k] - a[k] for k in range(3)], [c[k] - a[k] for k in range(3)]
        n = (u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0])
        size = math.sqrt(sum(x * x for x in n)) or 1
        out += struct.pack("<12fH", *(x / size for x in n), *a, *b, *c, 0)
    return bytes(out)
