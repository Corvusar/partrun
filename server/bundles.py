"""A project's 3D model: one bundle of welded, quantised meshes and where each copy sits.

The bundle is derived from the project's repository, so it lives outside the ledger, like a
relay photo. The phone fetches it by its SHA-256 and keeps it offline. The server's own copies
share a limit per account, and the oldest ones a phone has saved make room. See docs/ledger-api.md.
"""
import gzip
import hashlib
import json
import math
import os
import struct
from array import array
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field
from starlette.concurrency import run_in_threadpool

from main import Auth, Engineer, database, limited, lock_account

router = APIRouter()
LIMIT = 16 * 1024 * 1024
KINDS = ("printed", "bought", "reference")


def storage_limit():
    """Bytes of models the server keeps for one account, as stored: gzipped."""
    return int(os.environ.get("PARTRUN_MODEL_STORAGE_MB") or 100) * 1_000_000


def invalid(reason):
    return HTTPException(422, {"code": "invalid_bundle", "reason": reason})


def need(condition):
    # Not assert: python -O leaves those out.
    if not condition:
        raise ValueError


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
        need(manifest["format"] == 1 and isinstance(meshes, list) and isinstance(instances, list))
        need(1 <= len(meshes) <= 2000 and 1 <= len(instances) <= 5000)
        body, names = memoryview(data)[start:], set()
        for mesh in meshes:
            name, vertices, triangles = mesh["name"], mesh["vertices"], mesh["triangles"]
            width, positions, indices = mesh["indexSize"], mesh["positions"], mesh["indices"]
            need(isinstance(name, str) and 0 < len(name) <= 100 and name not in names)
            need(all(isinstance(v, int) and v >= 0 for v in (vertices, triangles, positions, indices)))
            need(width in (2, 4) and (width == 4 or vertices <= 65536) and positions % 4 == 0 and indices % 4 == 0)
            need(positions + vertices * 6 <= len(body) and indices + triangles * 3 * width <= len(body))
            need(all(isinstance(v, (int, float)) and math.isfinite(v) for v in (*mesh["origin"], *mesh["scale"])))
            need(len(mesh["origin"]) == len(mesh["scale"]) == 3)
            values = array("H" if width == 2 else "I")
            values.frombytes(body[indices:indices + triangles * 3 * width])
            need(not values or max(values) < vertices)
            names.add(name)
        for item in instances:
            need(item["mesh"] in names and item["kind"] in KINDS and isinstance(item["shell"], bool))
            need(isinstance(item["name"], str) and len(item["name"]) <= 100)
            need(item["part"] is None or (isinstance(item["part"], str) and len(item["part"]) <= 100))
            need(len(item["transform"]) == 12 and len(item["explode"]) == 3)
            need(all(isinstance(v, (int, float)) and math.isfinite(v) for v in (*item["transform"], *item["explode"])))
    except (ValueError, KeyError, TypeError, OverflowError, RecursionError) as error:
        raise invalid("the manifest doesn't match the format") from error
    return manifest


def live_project(connection, account, project, held=False):
    """`held` keeps the project from being deleted until this transaction ends."""
    row = connection.execute("SELECT deleted_at FROM projects WHERE account_id = %s AND id = %s"
                             + (" FOR SHARE" if held else ""), (account, project)).fetchone()
    if row is None:
        raise HTTPException(404, "record_missing")
    if row["deleted_at"]:
        raise HTTPException(409, "project_deleted")


def store(account, project, data, author):
    manifest = check(data)
    digest = hashlib.sha256(data).hexdigest()
    packed = gzip.compress(data, 6)
    with database() as connection:
        live_project(connection, account, project, held=True)
        # One upload at a time per account, so two can't both take the last space.
        lock_account(connection, account)
        freed = make_room(connection, account, project, len(packed))
        connection.execute("""INSERT INTO model_bundles (account_id, id, sha256, size, gz, meshes, instances, author)
            VALUES (%s, %s, %s, %s, %s, %s, %s, %s) ON CONFLICT (account_id, id) DO UPDATE SET
            kept_at = CASE WHEN model_bundles.sha256 = excluded.sha256 THEN model_bundles.kept_at END,
            sha256 = excluded.sha256, size = excluded.size, gz = excluded.gz, meshes = excluded.meshes,
            instances = excluded.instances, author = excluded.author, updated_at = now()""",
            (account, project, digest, len(data), packed, len(manifest["meshes"]), len(manifest["instances"]), author))
    return {"sha256": digest, "size": len(data), "meshes": len(manifest["meshes"]),
            "instances": len(manifest["instances"]), "freed": freed}


def make_room(connection, account, project, size):
    """Drops the server's copy of the oldest models a phone has saved, until this one fits. Returns their projects.
    Without enough of those it refuses, because dropping any other copy would lose the model.
    Locked, so a phone can't report its copy gone in between."""
    others = connection.execute("""SELECT m.id, p.name, octet_length(m.gz) AS bytes, m.kept_at IS NOT NULL AS kept
        FROM model_bundles m JOIN projects p ON p.account_id = m.account_id AND p.id = m.id
        WHERE m.account_id = %s AND m.id <> %s AND octet_length(m.gz) > 0 AND p.deleted_at IS NULL
        ORDER BY m.updated_at, m.id FOR NO KEY UPDATE OF m""", (account, project)).fetchall()
    limit = storage_limit()
    over, drop = sum(m["bytes"] for m in others) + size - limit, []
    for model in others:
        if over > 0 and model["kept"]:
            over -= model["bytes"]
            drop.append(model)
    if over > 0:
        raise HTTPException(413, {"code": "storage_full", "limit": limit})
    empty(connection, account, [m["id"] for m in drop])
    return [m["name"] for m in drop]


def empty(connection, account, projects):
    """Drops the server's copies. The rows stay, so a phone still knows which model it holds."""
    connection.execute("UPDATE model_bundles SET gz = '' WHERE account_id = %s AND id = ANY(%s)", (account, projects))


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
    if not row["gz"]:
        raise HTTPException(404, "model_not_stored")
    tag = f'"{row["sha256"]}"'
    if request.headers.get("if-none-match") == tag:
        return Response(status_code=304, headers={"ETag": tag})
    return Response(bytes(row["gz"]), media_type="application/octet-stream",
                    headers={"Content-Encoding": "gzip", "ETag": tag})


class KeptBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    sha256: Annotated[str, Field(pattern=r"^[0-9a-f]{64}$")]
    kept: Annotated[bool, Field(strict=True)]


@router.put("/v1/projects/{project}/model/kept", status_code=204)
def keep_model(project: UUID, body: KeptBody, auth: Engineer):
    """The phone saved this exact model, or deleted its copy. A report about an older model changes nothing."""
    with database() as connection:
        live_project(connection, auth.account, project)
        connection.execute("""UPDATE model_bundles SET kept_at = CASE WHEN %s THEN COALESCE(kept_at, now()) END
            WHERE account_id = %s AND id = %s AND sha256 = %s""", (body.kept, auth.account, project, body.sha256))
    return Response(status_code=204)


@router.get("/v1/storage")
def storage(auth: Auth):
    with database() as connection:
        models = connection.execute("""SELECT m.id AS "projectID", p.name AS project, m.sha256, m.size,
                octet_length(m.gz) AS stored, m.kept_at IS NOT NULL AS kept, m.updated_at AS updated
            FROM model_bundles m JOIN projects p ON p.account_id = m.account_id AND p.id = m.id
            WHERE m.account_id = %s AND p.deleted_at IS NULL ORDER BY stored DESC, p.name""", (auth.account,)).fetchall()
    return {"limit": storage_limit(), "used": sum(m["stored"] for m in models), "models": models}


@router.delete("/v1/projects/{project}/model", status_code=204)
def drop_model(project: UUID, auth: Auth):
    """The engineer may delete any copy. An agent may only delete one that a phone has saved too."""
    with database() as connection:
        live_project(connection, auth.account, project)
        lock_account(connection, auth.account)
        if auth.agent:
            # Locked, so a phone can't report its copy gone between the check and the delete.
            row = connection.execute("""SELECT octet_length(gz) > 0 AS stored, kept_at IS NOT NULL AS kept
                FROM model_bundles WHERE account_id = %s AND id = %s FOR UPDATE""", (auth.account, project)).fetchone()
            if row is None:
                raise HTTPException(404, "record_missing")
            if row["stored"] and not row["kept"]:
                raise HTTPException(409, "last_copy")
        empty(connection, auth.account, [project])
    return Response(status_code=204)


@router.delete("/v1/storage/models", status_code=204)
def drop_models(auth: Engineer):
    with database() as connection:
        lock_account(connection, auth.account)
        connection.execute("UPDATE model_bundles SET gz = '' WHERE account_id = %s", (auth.account,))
    return Response(status_code=204)
