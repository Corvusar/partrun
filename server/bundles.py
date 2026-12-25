"""A project's 3D model: one bundle of welded, quantised meshes and where each copy sits.

The bundle is derived from the project's repository, so it lives outside the ledger, like a
relay photo. The phone fetches it by its SHA-256 and keeps it offline. See docs/ledger-api.md.
"""
import gzip
import hashlib
import json
import math
import struct
from array import array
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request, Response
from starlette.concurrency import run_in_threadpool

from main import Auth, database, limited

router = APIRouter()
LIMIT = 16 * 1024 * 1024
KINDS = ("printed", "bought", "reference")


def invalid(reason):
    return HTTPException(422, {"code": "invalid_bundle", "reason": reason})


def check(data):
    """The manifest, after checking the layout, every offset and every index. Raises 422."""
    if data[:4] != b"PRM1" or len(data) < 8:
        raise invalid("not a PartRun model bundle")
    length = struct.unpack_from("<I", data, 4)[0]
    start = 8 + length + (-(8 + length) % 4)
    if start > len(data):
        raise invalid("cut short")
    try:
        manifest = json.loads(data[8:8 + length])
        meshes, instances = manifest["meshes"], manifest["instances"]
        assert manifest["format"] == 1 and isinstance(meshes, list) and isinstance(instances, list)
        assert 1 <= len(meshes) <= 2000 and 1 <= len(instances) <= 5000
        body, names = memoryview(data)[start:], set()
        for mesh in meshes:
            name, vertices, triangles = mesh["name"], mesh["vertices"], mesh["triangles"]
            width, positions, indices = mesh["indexSize"], mesh["positions"], mesh["indices"]
            assert isinstance(name, str) and 0 < len(name) <= 100 and name not in names
            assert all(isinstance(v, int) and v >= 0 for v in (vertices, triangles, positions, indices))
            assert width in (2, 4) and (width == 4 or vertices <= 65536) and positions % 4 == 0 and indices % 4 == 0
            assert positions + vertices * 6 <= len(body) and indices + triangles * 3 * width <= len(body)
            assert all(isinstance(v, (int, float)) and math.isfinite(v) for v in (*mesh["origin"], *mesh["scale"]))
            assert len(mesh["origin"]) == len(mesh["scale"]) == 3
            values = array("H" if width == 2 else "I")
            values.frombytes(body[indices:indices + triangles * 3 * width])
            assert not values or max(values) < vertices
            names.add(name)
        for item in instances:
            assert item["mesh"] in names and item["kind"] in KINDS and isinstance(item["shell"], bool)
            assert isinstance(item["name"], str) and len(item["name"]) <= 100
            assert item["part"] is None or (isinstance(item["part"], str) and len(item["part"]) <= 100)
            assert len(item["transform"]) == 12 and len(item["explode"]) == 3
            assert all(isinstance(v, (int, float)) and math.isfinite(v) for v in (*item["transform"], *item["explode"]))
    except (ValueError, KeyError, TypeError, AssertionError) as error:
        raise invalid("the manifest doesn't match the format") from error
    return manifest


def live_project(connection, account, project):
    row = connection.execute("SELECT deleted_at FROM projects WHERE account_id = %s AND id = %s",
                             (account, project)).fetchone()
    if row is None:
        raise HTTPException(404, "record_missing")
    if row["deleted_at"]:
        raise HTTPException(409, "project_deleted")


def store(account, project, data, author):
    manifest = check(data)
    digest = hashlib.sha256(data).hexdigest()
    packed = gzip.compress(data, 6)
    with database() as connection:
        live_project(connection, account, project)
        connection.execute("""INSERT INTO model_bundles (account_id, id, sha256, size, gz, meshes, instances, author)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s) ON CONFLICT (account_id, id) DO UPDATE SET
            sha256 = excluded.sha256, size = excluded.size, gz = excluded.gz, meshes = excluded.meshes,
            instances = excluded.instances, author = excluded.author, updated_at = now()""",
            (account, project, digest, len(data), packed, len(manifest["meshes"]), len(manifest["instances"]), author))
    return {"sha256": digest, "size": len(data), "meshes": len(manifest["meshes"]),
            "instances": len(manifest["instances"])}


@router.put("/v1/projects/{project}/model")
async def upload_model(project: UUID, request: Request, auth: Auth):
    """Replaces the project's model. Agents may upload: it changes no demand or stock."""
    limited(request, "model", 20, 60)
    declared = request.headers.get("content-length")
    if not declared or not declared.isdigit():
        raise HTTPException(411, "length_required")
    if int(declared) > LIMIT:
        raise HTTPException(413, "too_large")
    data = await request.body()
    if len(data) > LIMIT:
        raise HTTPException(413, "too_large")
    return await run_in_threadpool(store, auth.account, project, data, auth.agent and auth.agent["name"])


def fetch(account, project):
    with database() as connection:
        live_project(connection, account, project)
        return connection.execute("SELECT sha256, gz FROM model_bundles WHERE account_id = %s AND id = %s",
                                  (account, project)).fetchone()


@router.get("/v1/projects/{project}/model")
async def download_model(project: UUID, request: Request, auth: Auth):
    row = await run_in_threadpool(fetch, auth.account, project)
    if row is None:
        raise HTTPException(404, "record_missing")
    tag = f'"{row["sha256"]}"'
    if request.headers.get("if-none-match") == tag:
        return Response(status_code=304, headers={"ETag": tag})
    return Response(bytes(row["gz"]), media_type="application/octet-stream",
                    headers={"Content-Encoding": "gzip", "ETag": tag})
