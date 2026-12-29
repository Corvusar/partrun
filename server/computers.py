"""Connected computers. A computer is one row in `agents`: the token its CLI and agents share.

The engineer connects one with a short code or the recovery key. Phone messages can start
work on a computer, so they need a second token, which the computer can collect once, and
only while the engineer has messages switched on for it.
"""
import secrets
from typing import Annotated
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field

from main import AgentBody, Auth, Engineer, database, digest, limited, lock_account, still_allowed
from relay import add_host, new_code, project_names, revoke, take_code

router = APIRouter()


class ConnectBody(AgentBody):
    code: Annotated[str, Field(min_length=8, max_length=16)]


class ComputerBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    messages: Annotated[bool, Field(strict=True)]


def connect(connection, account, name, previous=None):
    """A new token. The computer's last one, even expired, keeps its entry, its messages and its threads."""
    token = secrets.token_urlsafe(32)
    # One writer per account, so the limit holds under concurrent requests.
    lock_account(connection, account)
    connection.execute("DELETE FROM agents WHERE expires_at <= now() - interval '1 year'")
    known = previous and connection.execute("SELECT id FROM agents WHERE account_id = %s AND token_hash = %s",
                                            (account, digest(previous))).fetchone()
    key = known["id"] if known else uuid4()
    count = connection.execute("""SELECT count(*) AS n FROM agents
        WHERE account_id = %s AND expires_at > now() AND id <> %s""", (account, key)).fetchone()["n"]
    if count >= 20:
        raise HTTPException(409, "too_many_agents")
    row = connection.execute("""INSERT INTO agents (id, account_id, name, token_hash, expires_at)
        VALUES (%s, %s, %s, %s, now() + interval '90 days')
        ON CONFLICT (id) DO UPDATE SET name = excluded.name, token_hash = excluded.token_hash,
            expires_at = excluded.expires_at
        RETURNING id, name, expires_at AS expires""", (key, account, name, digest(token))).fetchone()
    return {**row, "token": token, "renewed": bool(known)}


def host_of(connection, account, computer):
    return connection.execute("""SELECT id FROM hosts WHERE account_id = %s AND revoked_at IS NULL
        AND (computer_id = %s OR id = %s)""", (account, computer, computer)).fetchone()


def disconnect(connection, account, computer):
    """Ends everything the computer can do. Also takes a workstation paired with its own code, by its host ID."""
    # Collecting access to messages takes this lock too, so it can't slip in behind.
    lock_account(connection, account)
    host = host_of(connection, account, computer)
    if host:
        revoke(connection, account, host["id"])
    gone = connection.execute("DELETE FROM agents WHERE account_id = %s AND id = %s", (account, computer)).rowcount
    if not host and not gone:
        raise HTTPException(404, "record_missing")


def end_access(connection, account):
    """Every session, token, workstation and unused code of an account. Returns the names of the computers.
    The caller holds the account's lock, which everything that grants access takes first."""
    names = [r["name"] for r in connection.execute("""
        SELECT a.name FROM agents a WHERE a.account_id = %s AND (a.expires_at > now()
            OR EXISTS (SELECT 1 FROM hosts h WHERE h.computer_id = a.id AND h.revoked_at IS NULL))
        UNION ALL SELECT h.name FROM hosts h WHERE h.account_id = %s AND h.revoked_at IS NULL AND h.computer_id IS NULL
        ORDER BY name""", (account, account))]
    for host in connection.execute("SELECT id FROM hosts WHERE account_id = %s AND revoked_at IS NULL ORDER BY id",
                                   (account,)).fetchall():
        revoke(connection, account, host["id"])
    for table in ("agents", "pairings", "sessions"):
        connection.execute(f"DELETE FROM {table} WHERE account_id = %s", (account,))
    return names


@router.post("/v1/computers/code", status_code=201)
def create_code(auth: Engineer):
    return new_code(auth, "computer")


@router.post("/v1/computers", status_code=201)
def connect_computer(body: ConnectBody, request: Request):
    # The same allowance as pairing, so guessing is no faster with two routes.
    limited(request, "pair", 10, 60)
    with database() as connection:
        account = take_code(connection, body.code, "computer")
        return {**connect(connection, account, body.name, body.previous),
                "projects": project_names(connection, account)}


@router.get("/v1/computers")
def list_computers(auth: Engineer):
    """Workstations paired with their own code have no `access`: they only relay messages."""
    with database() as connection:
        return connection.execute("""
            SELECT a.id, a.name, a.created_at AS created, greatest(a.seen_at, h.seen_at) AS seen,
                   a.expires_at AS expires, a.expires_at > now() AS access, a.messages,
                   h.id AS "hostID", COALESCE(h.seen_at > now() - interval '60 seconds', false) AS online
            FROM agents a LEFT JOIN hosts h ON h.computer_id = a.id AND h.revoked_at IS NULL
            WHERE a.account_id = %s
            UNION ALL
            SELECT h.id, h.name, h.created_at, h.seen_at, NULL, false, true, h.id,
                   COALESCE(h.seen_at > now() - interval '60 seconds', false)
            FROM hosts h WHERE h.account_id = %s AND h.revoked_at IS NULL AND h.computer_id IS NULL
            ORDER BY created, id""", (auth.account, auth.account)).fetchall()


@router.patch("/v1/computers/{computer_id}", status_code=204)
def switch_messages(computer_id: UUID, body: ComputerBody, auth: Engineer):
    with database() as connection:
        lock_account(connection, auth.account)
        host = host_of(connection, auth.account, computer_id)
        if host and not body.messages:
            revoke(connection, auth.account, host["id"])
        found = connection.execute("UPDATE agents SET messages = %s WHERE account_id = %s AND id = %s",
                                   (body.messages, auth.account, computer_id)).rowcount
        if not found and not host:
            raise HTTPException(404, "record_missing")
    return Response(status_code=204)


@router.delete("/v1/computers/{computer_id}", status_code=204)
def disconnect_computer(computer_id: UUID, auth: Engineer):
    with database() as connection:
        disconnect(connection, auth.account, computer_id)
    return Response(status_code=204)


@router.post("/v1/computers/messages", status_code=201)
def collect_messages(auth: Auth):
    """The relay token, for the computer itself. Once: anything else holding its BOM token can't get a second."""
    if not auth.agent:
        raise HTTPException(403, "computer_required")
    with database() as connection:
        still_allowed(connection, auth)
        row = connection.execute("SELECT messages FROM agents WHERE id = %s", (auth.agent["id"],)).fetchone()
        if not row or not row["messages"]:
            raise HTTPException(403, "messages_off")
        if host_of(connection, auth.account, auth.agent["id"]):
            raise HTTPException(409, "messages_collected")
        return add_host(connection, auth.account, auth.agent["name"], auth.agent["id"])
