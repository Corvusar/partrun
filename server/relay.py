"""Workstation pairing and the agent relay.

The engineer queues a message for the thread bound to a project. The paired host
long-polls for it, runs it on the local agent and reports each step. A message
never moves backwards. When the host can't tell whether a message reached the
agent it reports `uncertain`, and only the engineer can send it again.
"""
import asyncio
import base64
import binascii
import hashlib
import json
import os
import secrets
from typing import Annotated, Literal, NamedTuple
from uuid import UUID, uuid4

import psycopg
from fastapi import APIRouter, Depends, Header, HTTPException, Query, Request, Response
from fastapi.responses import JSONResponse
from psycopg import sql
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb
from starlette.concurrency import run_in_threadpool
from pydantic import BaseModel, ConfigDict, Field

from ledger import Name
from main import TOKEN, Engineer, database, digest, limited, lock_account, spend, still_allowed

router = APIRouter()

# Crockford base32 without I, L, O and U, so a code read aloud survives.
ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
UNSTARTED = ("queued", "delivered", "waiting")
OPEN = (*UNSTARTED, "sending", "running", "uncertain")
FINAL = ("completed", "failed", "interrupted", "cancelled")
PHOTO_BYTES = 2_000_000
# The states a host may move a message into, and where each may come from.
NEXT = {
    "delivered": {"queued"},
    "waiting": {"delivered", "waiting"},
    "sending": {"queued", "delivered", "waiting"},
    # The host can find an uncertain message in the agent's history after all.
    "running": {"sending", "uncertain"},
    "uncertain": {"sending", "running"},
    "completed": {"sending", "running", "uncertain"},
    "interrupted": {"sending", "running", "uncertain"},
    "failed": {*UNSTARTED, "sending", "running", "uncertain"},
}
Reason = Annotated[str, Field(pattern=r"^[a-z_]{1,40}$")]
TurnID = Annotated[str, Field(min_length=1, max_length=128, pattern=r"^[A-Za-z0-9_.:-]+$")]
ThreadID = Annotated[str, Field(min_length=1, max_length=128, pattern=r"^[A-Za-z0-9_.:-]+$")]


def normal_code(value):
    value = value.upper().replace("-", "").replace(" ", "")
    value = value.translate(str.maketrans("OIL", "011"))
    return value if len(value) == 8 and all(c in ALPHABET for c in value) else None


def notify(connection, host_id):
    # Delivered when the transaction commits, which wakes that host's long poll.
    connection.execute("SELECT pg_notify('relay', %s)", (host_id.hex,))


# The one long poll each host may have open. Waiting costs no thread and no database connection.
polls = {}


async def listen():
    """One connection hears every host's notifications and wakes the poll they are for."""
    while True:
        try:
            async with await psycopg.AsyncConnection.connect(os.environ["DATABASE_URL"], connect_timeout=5,
                                                             autocommit=True) as connection:
                await connection.execute("LISTEN relay")
                # Whatever happened while nobody listened: let every poll look again.
                for poll in list(polls.values()):
                    poll.set()
                async for note in connection.notifies():
                    if poll := polls.get(note.payload):
                        poll.set()
        except (psycopg.Error, OSError):
            await asyncio.sleep(2)


# Any two-part key works, as long as nothing else locks with the same first part.
FEED = "738527403, hashtext(%s::text)"


def record(connection, account, binding, message, kind, body, event_id=None):
    # An event's number is given out before its transaction ends, so a later number can become visible first.
    # Writers share this lock, and a reader waits for the ones still under way instead of reading past them.
    connection.execute(f"SELECT pg_advisory_xact_lock_shared({FEED})", (account,))
    connection.execute("""INSERT INTO relay_events (account_id, event_id, binding_id, message_id, kind, body)
        VALUES (%s, %s, %s, %s, %s, %s)""", (account, event_id or uuid4(), binding, message, kind, Jsonb(body)))


def close(connection, account, where, values, state, reason):
    """Move every matching open message to `state`, and say why in the transcript."""
    rows = connection.execute(sql.SQL("""UPDATE relay_messages m SET state=%s, updated_at=now()
        WHERE m.account_id=%s AND ({}) RETURNING m.id, m.binding_id, m.attempt""").format(sql.SQL(where)),
        (state, account, *values)).fetchall()
    for row in rows:
        record(connection, account, row["binding_id"], row["id"], "status",
               {"state": state, "attempt": row["attempt"], "reason": reason})
    if state in FINAL:
        ended(connection, account, [row["id"] for row in rows])


def ended(connection, account, messages):
    """A finished message keeps no photo, and nothing it asked can be answered any more."""
    if not messages:
        return
    connection.execute("DELETE FROM relay_photos WHERE account_id = %s AND message_id = ANY(%s)", (account, messages))
    for row in connection.execute("""UPDATE relay_requests SET state = 'expired'
            WHERE account_id = %s AND message_id = ANY(%s) AND state IN ('open', 'answered')
            RETURNING id, message_id, binding_id""", (account, messages)).fetchall():
        record(connection, account, row["binding_id"], row["message_id"], "resolution",
               {"requestID": str(row["id"]), "state": "expired"})


def clean_jpeg(data):
    """The image without its metadata segments: EXIF with any location, XMP and comments.
    The colour profile stays, so the agent sees the colours the camera saw."""
    invalid = HTTPException(422, "invalid_photo")
    if len(data) > PHOTO_BYTES or data[:2] != b"\xff\xd8" or data[-2:] != b"\xff\xd9":
        raise invalid
    out, i = bytearray(b"\xff\xd8"), 2
    while i + 1 < len(data):
        if data[i] != 0xFF:
            raise invalid
        marker = data[i + 1]
        if marker == 0xFF:
            i += 1
        elif marker == 0xDA:
            # Start of scan: everything after it is image data.
            return bytes(out + data[i:])
        elif 0xD0 <= marker <= 0xD7 or marker == 0x01:
            out += data[i:i + 2]
            i += 2
        else:
            length = int.from_bytes(data[i + 2:i + 4], "big")
            if length < 2 or i + 2 + length > len(data):
                raise invalid
            segment = data[i:i + 2 + length]
            icc = marker == 0xE2 and segment[4:16] == b"ICC_PROFILE\x00"
            if not (0xE1 <= marker <= 0xEF or marker == 0xFE) or icc:
                out += segment
            i += 2 + length
    raise invalid


# Hosts

class Host(NamedTuple):
    id: UUID
    account: UUID
    name: str


def host_required(authorization: Annotated[str | None, Header()] = None):
    scheme, _, token = (authorization or "").partition(" ")
    if scheme.lower() != "bearer" or not TOKEN.fullmatch(token):
        raise HTTPException(401, "unauthorized")
    with database() as connection:
        row = connection.execute("""UPDATE hosts SET seen_at = now()
            WHERE token_hash = %s AND revoked_at IS NULL RETURNING id, account_id, name""",
            (digest(token),)).fetchone()
    if row is None:
        raise HTTPException(401, "unauthorized")
    return Host(row["id"], row["account_id"], row["name"])


HostAuth = Annotated[Host, Depends(host_required)]


class PairBody(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    code: Annotated[str, Field(min_length=8, max_length=16)]
    name: Name


@router.post("/v1/pairings", status_code=201)
def create_pairing(auth: Engineer):
    return new_code(auth, "messages")


def new_code(auth, kind):
    code = "".join(secrets.choice(ALPHABET) for _ in range(8))
    with database() as connection:
        still_allowed(connection, auth)
        connection.execute("DELETE FROM pairings WHERE expires_at <= now()")
        live = connection.execute("SELECT count(*) AS n FROM pairings WHERE account_id = %s",
                                  (auth.account,)).fetchone()["n"]
        if live >= 5:
            raise HTTPException(409, "too_many_pairings")
        row = connection.execute("""INSERT INTO pairings (code_hash, account_id, expires_at, kind)
            VALUES (%s, %s, now() + interval '10 minutes', %s) RETURNING expires_at""",
            (digest(code), auth.account, kind)).fetchone()
    return {"code": f"{code[:4]}-{code[4:]}", "expires": row["expires_at"]}


def take_code(connection, code, kind):
    """The account a code belongs to. Deleting the code is what makes it single-use, even for two computers racing."""
    code = normal_code(code)
    found = code and connection.execute("SELECT account_id FROM pairings WHERE code_hash = %s AND kind = %s",
                                        (digest(code), kind)).fetchone()
    if found:
        # Account first, then code: the order in which a replaced recovery key deletes them.
        lock_account(connection, found["account_id"])
    row = code and connection.execute("""DELETE FROM pairings WHERE code_hash = %s AND kind = %s
        RETURNING account_id, expires_at > now() AS live""", (digest(code), kind)).fetchone()
    if not row or not row["live"]:
        raise HTTPException(401, "invalid_code")
    return row["account_id"]


def project_names(connection, account):
    """What a person recognises their workspace by, before trusting a code."""
    return [r["name"] for r in connection.execute(
        "SELECT name FROM projects WHERE account_id = %s AND deleted_at IS NULL ORDER BY name LIMIT 50", (account,))]


def add_host(connection, account, name, computer=None):
    token, host_id = secrets.token_urlsafe(32), uuid4()
    lock_account(connection, account)
    hosts = connection.execute("SELECT count(*) AS n FROM hosts WHERE account_id = %s AND revoked_at IS NULL",
                               (account,)).fetchone()["n"]
    if hosts >= 10:
        raise HTTPException(409, "too_many_hosts")
    connection.execute("INSERT INTO hosts (id, account_id, name, token_hash, computer_id) VALUES (%s, %s, %s, %s, %s)",
                       (host_id, account, name, digest(token), computer))
    return {"hostID": host_id, "token": token, "projects": project_names(connection, account)}


@router.post("/v1/bridge/pair", status_code=201)
def pair(body: PairBody, request: Request):
    limited(request, "pair", 10, 60)
    with database() as connection:
        return add_host(connection, take_code(connection, body.code, "messages"), body.name)


@router.delete("/v1/bridge/host", status_code=204)
def unpair(host: HostAuth):
    with database() as connection:
        revoke(connection, host.account, host.id)
    return Response(status_code=204)


def revoke(connection, account, host_id):
    found = connection.execute("""UPDATE hosts SET token_hash = NULL, revoked_at = now()
        WHERE account_id = %s AND id = %s AND revoked_at IS NULL""", (account, host_id)).rowcount
    if not found:
        raise HTTPException(404, "record_missing")
    # The computer can't collect another token until the engineer turns messages on again.
    connection.execute("""UPDATE agents SET messages = false
        WHERE id = (SELECT computer_id FROM hosts WHERE id = %s)""", (host_id,))
    bindings = [r["id"] for r in connection.execute(
        "UPDATE bindings SET removed_at = now() WHERE host_id = %s AND removed_at IS NULL RETURNING id", (host_id,))]
    close(connection, account, "binding_id = ANY(%s) AND state IN ('queued','delivered','waiting')",
          (bindings,), "cancelled", "host_revoked")
    # The host can't report on these any more. Its relay stops the turn when it sees the revocation.
    close(connection, account, """binding_id IN (SELECT id FROM bindings WHERE host_id = %s)
          AND state IN ('sending','running','uncertain')""", (host_id,), "interrupted", "host_revoked")
    notify(connection, host_id)


@router.get("/v1/hosts")
def list_hosts(auth: Engineer):
    with database() as connection:
        return connection.execute("""
            SELECT h.id, h.name, h.created_at AS created, h.seen_at AS seen,
                   COALESCE(h.seen_at > now() - interval '60 seconds', false) AS online,
                   COALESCE((SELECT jsonb_agg(jsonb_build_object('id', b.id, 'projectID', b.project_id,
                       'project', p.name, 'agent', b.agent, 'label', b.label) ORDER BY p.name)
                     FROM bindings b JOIN projects p ON p.account_id = b.account_id AND p.id = b.project_id
                     WHERE b.host_id = h.id AND b.removed_at IS NULL), '[]') AS bindings
            FROM hosts h WHERE h.account_id = %s AND h.revoked_at IS NULL ORDER BY h.created_at, h.id""",
            (auth.account,)).fetchall()


@router.delete("/v1/hosts/{host_id}", status_code=204)
def revoke_host(host_id: UUID, auth: Engineer):
    with database() as connection:
        revoke(connection, auth.account, host_id)
    return Response(status_code=204)


# Bindings

class BindBody(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    projectID: UUID
    agent: Literal["codex", "claude"]
    threadID: ThreadID
    label: Name


def unbind(connection, account, binding_id, host_id, reason):
    connection.execute("UPDATE bindings SET removed_at = now() WHERE id = %s", (binding_id,))
    # A message written for one thread must never reach another.
    close(connection, account, "binding_id = %s AND state IN ('queued','delivered','waiting')",
          (binding_id,), "cancelled", reason)
    notify(connection, host_id)


def unbind_project(connection, account, project_id):
    row = connection.execute("""SELECT id, host_id FROM bindings WHERE account_id = %s AND project_id = %s
        AND removed_at IS NULL FOR NO KEY UPDATE""", (account, project_id)).fetchone()
    if row:
        unbind(connection, account, row["id"], row["host_id"], "project_deleted")


@router.get("/v1/bridge/projects")
def host_projects(host: HostAuth):
    with database() as connection:
        return connection.execute("""SELECT id, name FROM projects WHERE account_id = %s AND deleted_at IS NULL
            ORDER BY name, id""", (host.account,)).fetchall()


@router.post("/v1/bridge/bindings", status_code=201)
def bind(body: BindBody, host: HostAuth):
    with database() as connection:
        lock_account(connection, host.account)
        # Revoked since this request was let in. A binding made now would keep the project from any other computer.
        if not connection.execute("SELECT 1 FROM hosts WHERE id = %s AND revoked_at IS NULL FOR SHARE", (host.id,)).fetchone():
            raise HTTPException(401, "unauthorized")
        # Shared locks on what a change depends on. Whoever is ending it finishes first, or sees this change.
        if not connection.execute("SELECT 1 FROM projects WHERE account_id = %s AND id = %s AND deleted_at IS NULL FOR SHARE",
                                  (host.account, body.projectID)).fetchone():
            raise HTTPException(404, "record_missing")
        current = connection.execute("""SELECT id, host_id, thread_id, agent FROM bindings
            WHERE account_id = %s AND project_id = %s AND removed_at IS NULL""",
            (host.account, body.projectID)).fetchone()
        if current and current["host_id"] != host.id:
            raise HTTPException(409, "project_bound")
        if current and (current["thread_id"], current["agent"]) == (body.threadID, body.agent):
            connection.execute("UPDATE bindings SET label = %s WHERE id = %s", (body.label, current["id"]))
            return {"id": current["id"], "projectID": body.projectID}
        if current:
            unbind(connection, host.account, current["id"], host.id, "thread_changed")
        binding = uuid4()
        connection.execute("""INSERT INTO bindings (id, account_id, host_id, project_id, agent, thread_id, label)
            VALUES (%s, %s, %s, %s, %s, %s, %s)""",
            (binding, host.account, host.id, body.projectID, body.agent, body.threadID, body.label))
    return {"id": binding, "projectID": body.projectID}


@router.delete("/v1/bridge/bindings/{binding_id}", status_code=204)
def host_unbind(binding_id: UUID, host: HostAuth):
    with database() as connection:
        if not connection.execute("SELECT 1 FROM bindings WHERE id = %s AND host_id = %s AND removed_at IS NULL FOR NO KEY UPDATE",
                                  (binding_id, host.id)).fetchone():
            raise HTTPException(404, "record_missing")
        unbind(connection, host.account, binding_id, host.id, "unbound")
    return Response(status_code=204)


@router.delete("/v1/bindings/{binding_id}", status_code=204)
def engineer_unbind(binding_id: UUID, auth: Engineer):
    with database() as connection:
        row = connection.execute("""SELECT host_id FROM bindings WHERE id = %s AND account_id = %s
            AND removed_at IS NULL FOR NO KEY UPDATE""", (binding_id, auth.account)).fetchone()
        if not row:
            raise HTTPException(404, "record_missing")
        unbind(connection, auth.account, binding_id, row["host_id"], "unbound")
    return Response(status_code=204)


# Messages, from the engineer

class MessageBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    projectID: UUID
    text: Annotated[str, Field(min_length=1, max_length=4000, pattern=r"\S")]
    # A JPEG, base64. The server removes its metadata before anyone else can read it.
    photo: Annotated[str, Field(max_length=2_700_000)] | None = None
    # The binding the engineer wrote for. A message queued offline must not reach a newer thread.
    bindingID: UUID | None = None


MESSAGE = """SELECT m.id, b.project_id AS "projectID", m.binding_id AS "bindingID", m.text, m.state,
    m.attempt, m.turn_id AS "turnID", m.photo, m.created_at AS created, m.updated_at AS updated
    FROM relay_messages m JOIN bindings b ON b.id = m.binding_id"""


@router.post("/v1/messages", status_code=201)
def send_message(body: MessageBody, auth: Engineer):
    spend(auth.account, body)
    photo = None
    if body.photo is not None:
        try:
            photo = clean_jpeg(base64.b64decode(body.photo, validate=True))
        except (binascii.Error, ValueError):
            raise HTTPException(422, "invalid_photo") from None
    parts = [str(body.projectID), body.text, hashlib.sha256(body.photo.encode()).hexdigest() if body.photo else None]
    body_hash = hashlib.sha256(json.dumps(parts).encode()).digest()
    with database() as connection:
        lock_account(connection, auth.account)
        seen = connection.execute("SELECT body_hash FROM relay_messages WHERE account_id = %s AND id = %s",
                                  (auth.account, body.id)).fetchone()
        if seen:
            if seen["body_hash"] != body_hash:
                raise HTTPException(409, "id_reused")
        else:
            binding = connection.execute("""SELECT id, host_id FROM bindings WHERE account_id = %s
                AND project_id = %s AND removed_at IS NULL FOR SHARE""", (auth.account, body.projectID)).fetchone()
            if not binding:
                raise HTTPException(409, "not_bound")
            if body.bindingID and body.bindingID != binding["id"]:
                raise HTTPException(409, "binding_changed")
            waiting = connection.execute("SELECT count(*) AS n FROM relay_messages WHERE binding_id = %s AND state = ANY(%s)",
                                         (binding["id"], list(OPEN))).fetchone()["n"]
            if waiting >= 20:
                raise HTTPException(409, "queue_full")
            connection.execute("""INSERT INTO relay_messages (account_id, id, binding_id, body_hash, text, state, photo)
                VALUES (%s, %s, %s, %s, %s, 'queued', %s)""",
                (auth.account, body.id, binding["id"], body_hash, body.text, photo is not None))
            if photo:
                connection.execute("INSERT INTO relay_photos VALUES (%s, %s, %s)", (auth.account, body.id, photo))
            record(connection, auth.account, binding["id"], body.id, "message",
                   {"text": body.text, "attempt": 1, "photo": photo is not None})
            notify(connection, binding["host_id"])
        return connection.execute(MESSAGE + " WHERE m.account_id = %s AND m.id = %s", (auth.account, body.id)).fetchone()


@router.get("/v1/messages")
def list_messages(auth: Engineer, project: UUID, limit: Annotated[int, Query(ge=1, le=200)] = 50):
    with database() as connection:
        rows = connection.execute(MESSAGE + """ WHERE m.account_id = %s AND b.project_id = %s
            ORDER BY m.created_at DESC, m.id DESC LIMIT %s""", (auth.account, project, limit)).fetchall()
    return rows[::-1]


def engineer_move(auth, message_id, allowed, change):
    with database() as connection:
        # The thread first, in the order unbinding and revoking lock them.
        connection.execute("""SELECT 1 FROM bindings WHERE id = (SELECT binding_id FROM relay_messages
            WHERE account_id = %s AND id = %s) FOR SHARE""", (auth.account, message_id))
        row = connection.execute("""SELECT m.state, m.attempt, m.binding_id, b.host_id, b.removed_at
            FROM relay_messages m JOIN bindings b ON b.id = m.binding_id
            WHERE m.account_id = %s AND m.id = %s FOR UPDATE OF m""", (auth.account, message_id)).fetchone()
        if not row:
            raise HTTPException(404, "record_missing")
        if row["state"] not in allowed:
            raise HTTPException(409, {"code": "message_closed", "state": row["state"]})
        change(connection, row)
        notify(connection, row["host_id"])
        return connection.execute(MESSAGE + " WHERE m.account_id = %s AND m.id = %s", (auth.account, message_id)).fetchone()


@router.post("/v1/messages/{message_id}/cancel")
def cancel_message(message_id: UUID, auth: Engineer):
    """Withdraw a message the agent hasn't started, or give up on one whose delivery is uncertain."""
    def change(connection, row):
        close(connection, auth.account, "id = %s", (message_id,), "cancelled", "engineer")
    return engineer_move(auth, message_id, (*UNSTARTED, "uncertain"), change)


@router.post("/v1/messages/{message_id}/resend")
def resend_message(message_id: UUID, auth: Engineer):
    """The engineer checked the agent and wants the message sent again. This can repeat a turn."""
    def change(connection, row):
        if row["removed_at"]:
            raise HTTPException(409, "not_bound")
        connection.execute("""UPDATE relay_messages SET state = 'queued', attempt = attempt + 1,
            turn_id = NULL, updated_at = now() WHERE account_id = %s AND id = %s""", (auth.account, message_id))
        record(connection, auth.account, row["binding_id"], message_id, "status",
               {"state": "queued", "attempt": row["attempt"] + 1, "reason": "resent"})
    return engineer_move(auth, message_id, ("uncertain",), change)


class AnswerBody(BaseModel):
    """Allow once or decline an approval. Answer a question, or say it has to wait (`later`)."""
    model_config = ConfigDict(extra="forbid")
    decision: Literal["accept", "decline", "later"] | None = None
    answers: dict[Annotated[str, Field(max_length=64)],
                  Annotated[list[Annotated[str, Field(min_length=1, max_length=500)]],
                            Field(min_length=1, max_length=5)]] | None = None


@router.post("/v1/requests/{request_id}")
def answer_request(request_id: UUID, body: AnswerBody, auth: Engineer):
    with database() as connection:
        request = connection.execute("""SELECT r.*, b.host_id, r.expires_at <= now() AS late
            FROM relay_requests r JOIN bindings b ON b.id = r.binding_id
            WHERE r.account_id = %s AND r.id = %s FOR UPDATE OF r""", (auth.account, request_id)).fetchone()
        if not request:
            raise HTTPException(404, "record_missing")
        if request["state"] == "open" and request["late"]:
            connection.execute("UPDATE relay_requests SET state = 'expired' WHERE account_id = %s AND id = %s",
                               (auth.account, request_id))
            record(connection, auth.account, request["binding_id"], request["message_id"], "resolution",
                   {"requestID": str(request_id), "state": "expired"})
            # Returned, not raised, so the expiry is saved.
            return JSONResponse({"detail": {"code": "request_expired", "state": "expired"}}, status_code=409)
        if request["state"] != "open":
            code = "request_expired" if request["state"] == "expired" else "request_closed"
            raise HTTPException(409, {"code": code, "state": request["state"]})
        if request["kind"] == "question":
            questions = {q["id"]: q for q in request["body"]["questions"]}
            if body.decision not in (None, "later") or (body.decision is None) == (body.answers is None):
                raise HTTPException(422, "invalid_answer")
            if body.answers is not None:
                if set(body.answers) != set(questions):
                    raise HTTPException(422, "invalid_answer")
                for key, values in body.answers.items():
                    labels = {o["label"] for o in questions[key].get("options", [])}
                    if labels and not questions[key].get("other") and not set(values) <= labels:
                        raise HTTPException(422, "invalid_answer")
        elif body.decision not in ("accept", "decline") or body.answers is not None:
            raise HTTPException(422, "invalid_answer")
        answer = body.model_dump(exclude_none=True)
        connection.execute("""UPDATE relay_requests SET state = 'answered', answer = %s
            WHERE account_id = %s AND id = %s""", (Jsonb(answer), auth.account, request_id))
        record(connection, auth.account, request["binding_id"], request["message_id"], "resolution",
               {"requestID": str(request_id), "state": "answered", **answer})
        notify(connection, request["host_id"])
    return {"id": request_id, "state": "answered", **answer}


@router.get("/v1/relay")
def relay_feed(auth: Engineer, after: Annotated[int | None, Query(ge=0, le=2**63-1)] = None,
               limit: Annotated[int, Query(ge=1, le=200)] = 100):
    """Transcript events in order. Without `after`, only the current cursor, to follow from now on."""
    with database() as connection:
        connection.execute(f"SELECT pg_advisory_xact_lock({FEED})", (auth.account,))
        if after is None:
            row = connection.execute("SELECT COALESCE(max(seq), 0) AS seq FROM relay_events WHERE account_id = %s",
                                     (auth.account,)).fetchone()
            return {"cursor": row["seq"], "events": []}
        events = connection.execute("""SELECT e.seq, b.project_id AS "projectID", e.binding_id AS "bindingID",
                e.message_id AS "messageID", e.kind, e.body, e.created_at AS at
            FROM relay_events e JOIN bindings b ON b.id = e.binding_id
            WHERE e.account_id = %s AND e.seq > %s ORDER BY e.seq LIMIT %s""",
            (auth.account, after, limit)).fetchall()
    return {"cursor": events[-1]["seq"] if events else after, "events": events}


# The host's side

class Status(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    kind: Literal["status"]
    message: UUID
    attempt: Annotated[int, Field(strict=True, ge=1, le=1000)]
    state: Literal["delivered", "waiting", "sending", "running", "uncertain", "completed", "interrupted", "failed"]
    turnID: TurnID | None = None
    reason: Reason | None = None


class AgentText(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    kind: Literal["agent"]
    message: UUID
    text: Annotated[str, Field(min_length=1, max_length=20000)]


class Activity(BaseModel):
    """What the agent did, never its command lines or output. Those stay on the host."""
    model_config = ConfigDict(extra="forbid")
    id: UUID
    kind: Literal["activity"]
    message: UUID
    item: Literal["command", "fileChange", "webSearch", "toolCall", "plan", "question", "permissions", "other"]
    status: Literal["started", "completed", "failed", "declined"]
    files: Annotated[int, Field(strict=True, ge=0, le=10000)] | None = None


Short = Annotated[str, Field(max_length=1000)]


class Option(BaseModel):
    model_config = ConfigDict(extra="forbid")
    label: Annotated[str, Field(min_length=1, max_length=200)]
    description: Annotated[str, Field(max_length=500)] = ""


class Question(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: Annotated[str, Field(pattern=r"^[A-Za-z0-9_.:-]{1,64}$")]
    header: Annotated[str, Field(max_length=100)] = ""
    question: Annotated[str, Field(min_length=1, max_length=1000)]
    options: Annotated[list[Option], Field(max_length=10)] = []
    other: bool = False


class Ask(BaseModel):
    """A question or approval the agent is waiting on. Command lines are shown so the engineer
    knows what they allow. Output never leaves the host."""
    model_config = ConfigDict(extra="forbid")
    id: UUID
    kind: Literal["request"]
    message: UUID
    request: UUID
    type: Literal["question", "command", "fileChange"]
    expiresIn: Annotated[int, Field(strict=True, ge=30, le=900)]
    questions: Annotated[list[Question], Field(min_length=1, max_length=5)] | None = None
    command: Short | None = None
    folder: Annotated[str, Field(max_length=200)] | None = None
    reason: Short | None = None
    files: Annotated[list[Annotated[str, Field(max_length=300)]], Field(max_length=50)] | None = None


class Resolved(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    kind: Literal["resolved"]
    message: UUID
    request: UUID
    state: Literal["applied", "expired"]


Event = Annotated[Status | AgentText | Activity | Ask | Resolved, Field(discriminator="kind")]


class EventBatch(BaseModel):
    model_config = ConfigDict(extra="forbid")
    events: Annotated[list[Event], Field(min_length=1, max_length=50)]


@router.get("/v1/bridge/inbox")
async def inbox(host: HostAuth, wait: Annotated[int, Query(ge=0, le=25)] = 0):
    if not wait:
        return await run_in_threadpool(read_inbox, host)
    # A newer poll replaces an older one, which is usually a connection that died without saying so.
    key, poll = host.id.hex, asyncio.Event()
    if older := polls.get(key):
        older.replaced = True
        older.set()
    # In place before reading, so a message queued in between still wakes it.
    polls[key] = poll
    try:
        result = await run_in_threadpool(read_inbox, host)
        if result["requests"] or any(m["state"] == "queued" for m in result["messages"]):
            return result
        try:
            await asyncio.wait_for(poll.wait(), wait)
        except TimeoutError:
            pass
        if getattr(poll, "replaced", False):
            # An error, so two relays sharing one token back off instead of waking each other in a loop.
            raise HTTPException(429, "rate_limited")
        return await run_in_threadpool(read_inbox, host)
    finally:
        if polls.get(key) is poll:
            del polls[key]


def read_inbox(host):
    with database() as connection:
        return pending(connection, host)


def pending(connection, host):
    if not connection.execute("SELECT 1 FROM hosts WHERE id = %s AND revoked_at IS NULL", (host.id,)).fetchone():
        raise HTTPException(401, "unauthorized")
    bindings = connection.execute("""SELECT b.id, b.project_id AS "projectID", p.name AS project, b.agent,
            b.thread_id AS "threadID", b.label
        FROM bindings b JOIN projects p ON p.account_id = b.account_id AND p.id = b.project_id
        WHERE b.host_id = %s AND b.removed_at IS NULL ORDER BY p.name, b.id""", (host.id,)).fetchall()
    # Messages the host already started stay listed after an unbind, so it can still report how they ended.
    messages = connection.execute("""SELECT m.id, m.binding_id AS "bindingID", m.text, m.state, m.attempt,
            m.turn_id AS "turnID", m.photo
        FROM relay_messages m JOIN bindings b ON b.id = m.binding_id
        WHERE b.host_id = %s AND m.state = ANY(%s) ORDER BY m.created_at, m.id LIMIT 100""",
        (host.id, list(OPEN))).fetchall()
    # Answers the host still has to give the agent.
    requests = connection.execute("""SELECT r.id, r.message_id AS message, r.kind AS type, r.answer
        FROM relay_requests r JOIN bindings b ON b.id = r.binding_id
        WHERE b.host_id = %s AND r.state = 'answered' ORDER BY r.created_at, r.id""", (host.id,)).fetchall()
    return {"hostID": host.id, "name": host.name, "bindings": bindings, "messages": messages, "requests": requests}


@router.get("/v1/bridge/messages/{message_id}/photo")
def host_photo(message_id: UUID, host: HostAuth):
    with database() as connection:
        row = connection.execute("""SELECT p.bytes FROM relay_photos p
            JOIN relay_messages m ON m.account_id = p.account_id AND m.id = p.message_id
            JOIN bindings b ON b.id = m.binding_id
            WHERE p.account_id = %s AND p.message_id = %s AND b.host_id = %s""",
            (host.account, message_id, host.id)).fetchone()
    if not row:
        raise HTTPException(404, "record_missing")
    return Response(bytes(row["bytes"]), media_type="image/jpeg")


@router.post("/v1/bridge/events")
def report(body: EventBatch, host: HostAuth):
    spend(host.account, body)
    results = []
    with database() as connection:
        for event in body.events:
            results.append(apply_event(connection, host, event))
    return {"results": results}


def apply_event(connection, host, event):
    # The message lock orders every report about it, including a repeat of this one.
    row = connection.execute("""SELECT m.state, m.attempt, m.binding_id FROM relay_messages m
        JOIN bindings b ON b.id = m.binding_id
        WHERE m.account_id = %s AND m.id = %s AND b.host_id = %s FOR UPDATE OF m""",
        (host.account, event.message, host.id)).fetchone()
    if not row:
        return {"id": event.id, "ok": False, "code": "record_missing"}
    if connection.execute("SELECT 1 FROM relay_events WHERE account_id = %s AND event_id = %s",
                          (host.account, event.id)).fetchone():
        return {"id": event.id, "ok": True}
    if isinstance(event, Status):
        if event.attempt != row["attempt"]:
            return {"id": event.id, "ok": False, "code": "stale_attempt", "state": row["state"]}
        if row["state"] not in NEXT[event.state]:
            return {"id": event.id, "ok": False, "code": "message_closed", "state": row["state"]}
        connection.execute("""UPDATE relay_messages SET state = %s, turn_id = COALESCE(%s, turn_id), updated_at = now()
            WHERE account_id = %s AND id = %s""", (event.state, event.turnID, host.account, event.message))
        body = event.model_dump(mode="json", exclude={"id", "kind", "message"}, exclude_none=True)
    elif isinstance(event, Ask):
        if row["state"] != "running":
            return {"id": event.id, "ok": False, "code": "message_closed", "state": row["state"]}
        details = event.model_dump(mode="json", exclude={"id", "kind", "message", "request", "type", "expiresIn"},
                                   exclude_none=True)
        expires = connection.execute("""INSERT INTO relay_requests (account_id, id, message_id, binding_id, kind, body, expires_at)
            VALUES (%s, %s, %s, %s, %s, %s, now() + make_interval(secs => %s)) RETURNING expires_at""",
            (host.account, event.request, event.message, row["binding_id"], event.type, Jsonb(details),
             event.expiresIn)).fetchone()["expires_at"]
        body = {"requestID": str(event.request), "type": event.type, "expires": expires.isoformat(), **details}
    elif isinstance(event, Resolved):
        request = connection.execute("""SELECT state FROM relay_requests WHERE account_id = %s AND id = %s
            AND message_id = %s FOR UPDATE""", (host.account, event.request, event.message)).fetchone()
        allowed = ("answered",) if event.state == "applied" else ("open", "answered")
        if not request or request["state"] not in allowed:
            return {"id": event.id, "ok": False, "code": "request_closed", "state": request and request["state"]}
        connection.execute("UPDATE relay_requests SET state = %s WHERE account_id = %s AND id = %s",
                           (event.state, host.account, event.request))
        body = {"requestID": str(event.request), "state": event.state}
        event = event.model_copy(update={"kind": "resolution"})
    elif row["state"] in UNSTARTED or row["state"] == "cancelled":
        # Agent output for a message the host never claimed is out of order.
        return {"id": event.id, "ok": False, "code": "message_closed", "state": row["state"]}
    else:
        body = event.model_dump(mode="json", exclude={"id", "kind", "message"}, exclude_none=True)
    record(connection, host.account, row["binding_id"], event.message, event.kind, body, event.id)
    if isinstance(event, Status) and event.state in FINAL:
        ended(connection, host.account, [event.message])
    return {"id": event.id, "ok": True}
