import asyncio
import hashlib
import ipaddress
import os
import re
import secrets
import threading
import time
from contextlib import asynccontextmanager
from datetime import datetime
from pathlib import Path
from typing import Annotated, Literal, NamedTuple
from uuid import UUID, uuid4

import psycopg
from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field
from psycopg.rows import dict_row

from ledger import AGENT_COMMANDS, FEATURES, Commands, DeleteProject, Ledger, LineIDs, Name, Paid, Receive, migrate


RECOVERY = re.compile(r"prk1\.([0-9a-f]{32})\.([A-Za-z0-9_-]{43})")
TOKEN = re.compile(r"[A-Za-z0-9_-]{43}")
# The AGPL asks whoever runs a changed server to offer its source to the people using it. The app links to this.
SOURCE = os.environ.get("PARTRUN_SOURCE_URL") or "https://github.com/Corvusar/partrun"
# Test servers set PARTRUN_SAMPLE_DATA=1. A real account starts empty.
SAMPLE = [
    ("bearing", "Sealed bearing", "608-2RS", "8 × 22 × 7 mm · 2RS seal",
     [("Robot V2", 3), ("CNC Prototype", 1)]),
    ("bolt", "Socket head bolt", "M5 × 25", "M5 thread · 25 mm length",
     [("Robot V2", 8)]),
    ("connector", "Connector", "XT60", "2 pin · solder cup", [("CNC Prototype", 4)]),
]


def database():
    return psycopg.connect(os.environ["DATABASE_URL"], connect_timeout=5, row_factory=dict_row)


def digest(value):
    return hashlib.sha256(value.encode("ascii")).digest()


@asynccontextmanager
async def lifespan(_app):
    with database() as connection:
        connection.execute("SELECT pg_advisory_xact_lock(738527401)")
        connection.execute(Path(__file__).with_name("schema.sql").read_text())
        migrate(connection)
    listener = asyncio.create_task(listen())
    yield
    listener.cancel()


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
window_lock = threading.Lock()
windows = {}
WINDOWS = 65536
DAILY_BYTES = 25_000_000


def address(request):
    """Who is asking, as far as the network can tell. One IPv6 customer holds a whole /64."""
    host = request.client.host if request.client else "unknown"
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return host
    if ip.version == 6 and ip.ipv4_mapped:
        return str(ip.ipv4_mapped)
    return str(ipaddress.ip_network((ip, 64), strict=False)) if ip.version == 6 else str(ip)


def limited(request, bucket, allowance, seconds):
    now = time.monotonic()
    key = (bucket, address(request))
    with window_lock:
        expires, count = windows.get(key, (0, 0))
        if expires <= now:
            if len(windows) >= WINDOWS:
                # Forget what has ended, or else what ends soonest. A full table must not lock everyone out.
                for old in [k for k, v in windows.items() if v[0] <= now] or sorted(windows, key=windows.get)[:WINDOWS // 8]:
                    del windows[old]
            expires, count = now + seconds, 0
        if count >= allowance:
            raise HTTPException(429, "rate_limited", {"Retry-After": str(max(1, int(expires - now)))})
        windows[key] = (expires, count + 1)


def spend(account, body):
    """Counts what an account writes today. Models have their own limit."""
    size = len(body.model_dump_json())
    with database() as connection:
        row = connection.execute("""INSERT INTO daily_writes VALUES (%s, current_date, %s)
            ON CONFLICT (account_id) DO UPDATE SET day = current_date, bytes = excluded.bytes
                + CASE WHEN daily_writes.day = current_date THEN daily_writes.bytes ELSE 0 END
            RETURNING bytes""", (account, size)).fetchone()
        if row["bytes"] > DAILY_BYTES:
            # Raising undoes the count, so a smaller write still fits.
            raise HTTPException(429, "daily_limit")


def setting(name, default):
    return int(os.environ.get(name) or default)


def admit(connection, device):
    """A few new accounts a day per device. Addresses don't count, because strangers share them.
    A script can make up devices, so the server as a whole has a limit too."""
    if os.environ.get("PARTRUN_SIGNUP") == "closed":
        raise HTTPException(403, "signup_closed")
    if device is None:
        raise HTTPException(400, "device_required")
    device = digest(str(device))
    # One new account at a time, so the limits hold under concurrent requests.
    connection.execute("SELECT pg_advisory_xact_lock(738527402)")
    connection.execute("DELETE FROM signups WHERE created_at <= now() - interval '1 day'")
    row = connection.execute("SELECT count(*) AS everyone, count(*) FILTER (WHERE device = %s) AS device FROM signups",
                             (device,)).fetchone()
    if row["device"] >= setting("PARTRUN_ACCOUNTS_PER_DEVICE", 2):
        raise HTTPException(429, "too_many_accounts")
    if row["everyone"] >= setting("PARTRUN_ACCOUNTS_PER_DAY", 500):
        raise HTTPException(429, "signups_full")
    connection.execute("INSERT INTO signups (device) VALUES (%s)", (device,))


@app.middleware("http")
async def response_policy(request, call_next):
    response = await call_next(request)
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    return response


@app.exception_handler(RequestValidationError)
async def bad_request(request, error):
    # Validation responses must not reflect recovery keys back to callers, so never echo values.
    body = {"detail": "invalid_request"}
    if request.url.path == "/v1/commands":
        # Where a command is wrong, so an agent writing a long build plan can fix it.
        body["errors"] = [{"at": ".".join(map(str, e["loc"][2:])) or "command", "problem": e["msg"][:200]}
                          for e in error.errors()[:10]]
    return JSONResponse(body, status_code=422)


class RecoveryBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    key: Annotated[str, Field(min_length=81, max_length=81)]


class PurchaseBody(Paid):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    partID: Annotated[str, Field(min_length=1, max_length=64)]
    quantity: Annotated[int, Field(strict=True, ge=1, le=999)]
    lineIDs: LineIDs | None = None


class AgentBody(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    name: Name
    # The token this computer already has, even an expired one. The same account renews its entry.
    previous: Annotated[str, Field(pattern=f"^{TOKEN.pattern}$")] | None = None


def session(connection, account_id):
    token = secrets.token_urlsafe(32)
    connection.execute("DELETE FROM sessions WHERE expires_at <= now()")
    connection.execute(
        "INSERT INTO sessions VALUES (%s, %s, now() + interval '30 days')",
        (digest(token), account_id),
    )
    return {"accountID": str(account_id), "token": token}


def lock_account(connection, account):
    """One writer at a time for whatever grants or ends access. Not FOR UPDATE: that would also block
    every insert that refers to the account, such as a relay event, and could deadlock with one."""
    return connection.execute("SELECT recovery_hash FROM accounts WHERE id = %s FOR NO KEY UPDATE", (account,)).fetchone()


def still_allowed(connection, auth):
    """Locks the account, then checks the caller's token again. A request can be let in just before a
    replaced recovery key ends its access, and must not hand out new access just after."""
    lock_account(connection, auth.account)
    table = "agents" if auth.agent else "sessions"
    if not connection.execute(f"SELECT 1 FROM {table} WHERE token_hash = %s", (auth.token_hash,)).fetchone():
        raise HTTPException(401, "unauthorized")


def same_secret(expected, key, account=None):
    """Whether a recovery key has this digest and, when given, belongs to this account."""
    parsed = RECOVERY.fullmatch(key)
    return bool(parsed) and (account is None or UUID(hex=parsed[1]) == account) \
        and secrets.compare_digest(expected, digest(parsed[2]))


class Caller(NamedTuple):
    account: UUID
    token_hash: bytes
    agent: dict | None
    expires: datetime


def login_required(authorization: Annotated[str | None, Header()] = None):
    scheme, _, token = (authorization or "").partition(" ")
    if scheme.lower() != "bearer" or not TOKEN.fullmatch(token):
        raise HTTPException(401, "unauthorized")
    token_hash = digest(token)
    with database() as connection:
        match = connection.execute(
            "SELECT account_id, expires_at, NULL::uuid AS id, NULL AS name, false AS quiet FROM sessions"
            " WHERE token_hash = %(token)s AND expires_at > now() UNION ALL"
            " SELECT account_id, expires_at, id, name,"
            " seen_at IS NULL OR seen_at < now() - interval '1 minute' FROM agents"
            " WHERE token_hash = %(token)s AND expires_at > now()",
            {"token": token_hash},
        ).fetchone()
    if match is None:
        raise HTTPException(401, "unauthorized")
    agent = {"id": match["id"], "name": match["name"]} if match["id"] else None
    if agent and match["quiet"]:
        with database() as connection:
            connection.execute("UPDATE agents SET seen_at = now() WHERE id = %s", (agent["id"],))
    return Caller(match["account_id"], token_hash, agent, match["expires_at"])


Auth = Annotated[Caller, Depends(login_required)]


def engineer_required(auth: Auth):
    if auth.agent:
        raise HTTPException(403, "engineer_required")
    return auth


Engineer = Annotated[Caller, Depends(engineer_required)]
# Which app sent the request. The caller claims this. The actor on an event is authenticated.
Via = Annotated[Literal["ios", "cli", "mcp"] | None, Header(alias="X-PartRun-Client")]


def snapshot(connection, account_id):
    # Fetch both collections in one statement so the project picker and its
    # lines always describe the same committed version.
    rows = connection.execute(
        """
        WITH shopping AS (
        SELECT p.id, p.name, p.code, p.spec, p.metadata, p.tags, p.price,
               COALESCE(b.lots, '[]'::jsonb) AS lots,
               COALESCE(o.orders, '[]'::jsonb) AS orders,
               COALESCE(r.items, '[]'::jsonb) AS requirements,
               COALESCE(b.quantity, 0)::bigint AS purchased,
               COALESCE(b.installed, 0)::bigint AS installed,
               COALESCE(b.review, false) AS "needsReview"
        FROM parts p
        LEFT JOIN LATERAL (
            SELECT jsonb_agg(jsonb_build_object('project', pr.name, 'quantity', d.quantity::bigint,
                                              'lineID', d.id, 'toBuy', d.to_buy::bigint,
                                              'projectID', pr.id, 'revision', d.revision,
                                              'reference', line.reference, 'reserved', d.reserved::bigint,
                                              'installed', i.installed::bigint,
                                              'incoming', d.incoming::bigint, 'spent', (
                                -- What was paid for the pieces this line holds: its share of each receipt.
                                SELECT jsonb_agg(jsonb_build_object('currency', s.currency, 'amount', s.amount::text,
                                                                    'pieces', s.pieces::bigint) ORDER BY s.currency)
                                FROM (SELECT t.currency, sum(a.quantity) AS pieces,
                                             trim_scale(round(sum(t.paid * a.quantity / t.quantity), 4)) AS amount
                                      FROM allocations a JOIN active_receipts t
                                          ON t.account_id=a.account_id AND t.id=a.receipt_id
                                      WHERE a.account_id=d.account_id AND a.line_id=d.id AND a.quantity > 0
                                          AND t.part_id=d.part_id AND t.paid IS NOT NULL
                                      GROUP BY t.currency) s))
                             ORDER BY pr.name,d.id) AS items
            FROM line_balances d JOIN demand line ON line.account_id=d.account_id AND line.id=d.id
            JOIN line_installed i ON i.account_id=d.account_id AND i.id=d.id
            JOIN projects pr ON pr.account_id=d.account_id AND pr.id=d.project_id
            WHERE d.account_id = p.account_id AND d.part_id = p.id AND d.quantity > 0
        ) r ON true
        LEFT JOIN LATERAL (
            SELECT sum(t.quantity) AS quantity, sum(held.installed) AS installed, bool_or(t.review) AS review,
                   jsonb_agg(jsonb_build_object('id',t.id,'quantity',t.quantity::bigint,
                       'received',t.created_at,'review',t.review,'free',(t.quantity-held.quantity)::bigint,
                       'installed',held.installed::bigint,
                       'paid',trim_scale(t.paid)::text,'currency',t.currency)
                       ORDER BY t.created_at DESC,t.id) AS lots
            FROM active_receipts t CROSS JOIN LATERAL (
                SELECT COALESCE(sum(a.quantity),0) AS quantity, COALESCE(sum(a.installed),0) AS installed
                FROM allocations a WHERE a.account_id=t.account_id AND a.receipt_id=t.id) held
            WHERE t.account_id=p.account_id AND t.part_id=p.id
        ) b ON true
        LEFT JOIN LATERAL (
            SELECT jsonb_agg(jsonb_build_object('id',x.id,'project',pr.name,
                             'remaining',x.remaining::bigint,'quantity',x.quantity::bigint)
                             ORDER BY pr.name,x.id) AS orders
            FROM order_balances x JOIN demand d ON d.account_id=x.account_id AND d.id=x.line_id
            JOIN projects pr ON pr.account_id=d.account_id AND pr.id=d.project_id
            WHERE x.account_id=p.account_id AND x.part_id=p.id AND x.remaining>0
        ) o ON true
        WHERE p.account_id = %s
        )
        , waiting AS (
        -- Proposals for the engineer, described the way the phone shows them.
        SELECT p.id, pr.id AS "projectID", pr.name AS project, p.author, p.reference,
               p.quantity::bigint AS quantity, COALESCE(d.quantity, 0)::bigint AS current,
               COALESCE(part.code, p.part->>'code') AS code, COALESCE(part.name, p.part->>'name') AS name,
               COALESCE(part.price, p.part->'price') AS price,
               CASE WHEN d.id IS NULL THEN 'add' WHEN d.part_id <> p.part_id THEN 'swap'
                    WHEN p.quantity = 0 THEN 'remove' ELSE 'change' END AS action,
               CASE WHEN d.part_id <> p.part_id THEN old.code END AS replaces,
               CASE WHEN d.id IS NULL THEN EXISTS (SELECT 1 FROM demand x WHERE x.account_id = p.account_id
                        AND x.project_id = pr.id AND x.part_id = p.part_id AND x.quantity > 0)
                    ELSE d.revision <> p.base_revision END AS stale,
               -- Approval reserves this before anything goes on the shopping list.
               COALESCE((SELECT sum(t.quantity - COALESCE((SELECT sum(a.quantity) FROM allocations a
                             WHERE a.account_id=t.account_id AND a.receipt_id=t.id),0))
                         FROM active_receipts t WHERE t.account_id=p.account_id
                         AND t.part_id=p.part_id AND NOT t.review),0)::bigint AS free
        FROM proposals p
        LEFT JOIN demand d ON d.account_id = p.account_id AND d.id = p.line_id
        JOIN projects pr ON pr.account_id = p.account_id AND pr.id = COALESCE(p.project_id, d.project_id)
        LEFT JOIN parts part ON part.account_id = p.account_id AND part.id = p.part_id
        LEFT JOIN parts old ON old.account_id = p.account_id AND old.id = d.part_id
        WHERE p.account_id = %s AND p.approved_by IS NULL AND p.rejected_by IS NULL AND pr.deleted_at IS NULL
        )
        SELECT COALESCE((SELECT jsonb_agg(shopping ORDER BY code,id) FROM shopping),'[]') AS parts,
               COALESCE((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name) ORDER BY name)
                         FROM projects WHERE account_id=%s AND deleted_at IS NULL),'[]') AS projects,
               COALESCE((SELECT jsonb_agg(waiting ORDER BY project, code, id) FROM waiting),'[]') AS proposals,
               COALESCE((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name,'address',address,
                                 'latitude',latitude,'longitude',longitude,'note',note) ORDER BY lower(name),id)
                         FROM shops WHERE account_id=%s AND deleted_at IS NULL),'[]') AS shops,
               COALESCE((SELECT stops FROM runs WHERE account_id=%s AND id=%s),'[]') AS stops,
               -- Each live project's build plan with the engineer's progress, keyed by step.
               COALESCE((SELECT jsonb_agg(jsonb_build_object('projectID',b.id,'revision',b.revision,
                                 'author',b.author,'plan',b.plan,'model',(
                                     SELECT jsonb_build_object('sha256',m.sha256,'size',m.size,'meshes',m.meshes,
                                                               'instances',m.instances,'author',m.author,
                                                               'stored',octet_length(m.gz) > 0,'kept',m.kept_at IS NOT NULL)
                                     FROM model_bundles m WHERE m.account_id=b.account_id AND m.id=b.id),
                                 'progress',COALESCE((
                                     SELECT jsonb_object_agg(g.step, jsonb_build_object('done',g.done,'note',g.note))
                                     FROM build_progress g WHERE g.account_id=b.account_id AND g.project_id=b.id),'{}'))
                                 ORDER BY pr.name,b.id)
                         FROM build_plans b JOIN projects pr ON pr.account_id=b.account_id AND pr.id=b.id
                         WHERE b.account_id=%s AND pr.deleted_at IS NULL),'[]') AS builds
        """,
        (account_id, account_id, account_id, account_id, account_id, account_id, account_id),
    ).fetchone()
    return {**rows, "features": FEATURES}


@app.get("/health")
def health():
    with database() as connection:
        connection.execute("SELECT 1")
    return {"status": "ok", "api": 1, "license": "AGPL-3.0-or-later", "source": SOURCE}


@app.post("/v1/accounts", status_code=201)
def create_account(request: Request, device: Annotated[UUID | None, Header(alias="X-PartRun-Device")] = None):
    limited(request, "create", 60, 60)
    account_id = uuid4()
    verifier = secrets.token_urlsafe(32)
    with database() as connection:
        admit(connection, device)
        connection.execute("INSERT INTO accounts VALUES (%s, %s)", (account_id, digest(verifier)))
        for part_id, name, code, spec, requirements in SAMPLE if os.environ.get("PARTRUN_SAMPLE_DATA") == "1" else ():
            connection.execute("INSERT INTO parts VALUES (%s, %s, %s, %s, %s)",
                               (account_id, part_id, name, code, spec))
            for project, quantity in requirements:
                connection.execute("INSERT INTO requirements VALUES (%s, %s, %s, %s)",
                                   (account_id, part_id, project, quantity))
        Ledger(connection, account_id).bootstrap()
        result = session(connection, account_id)
    return {**result, "recoveryKey": f"prk1.{account_id.hex}.{verifier}"}


@app.post("/v1/sessions")
def restore_account(body: RecoveryBody, request: Request):
    limited(request, "recover", 30, 60)
    parsed = RECOVERY.fullmatch(body.key)
    if not parsed:
        raise HTTPException(401, "invalid_key")
    account_id = UUID(hex=parsed[1])
    with database() as connection:
        # Locked, so a key that is being replaced can't open one last session behind the change.
        account = connection.execute("SELECT recovery_hash FROM accounts WHERE id = %s FOR SHARE", (account_id,)).fetchone()
        if not same_secret(account["recovery_hash"] if account else bytes(32), body.key) or not account:
            raise HTTPException(401, "invalid_key")
        return session(connection, account_id)


@app.post("/v1/recovery", status_code=201)
def start_key_change(body: RecoveryBody, request: Request, auth: Engineer):
    """Makes a new recovery key. Nothing changes until it's sent back, so losing it costs nothing."""
    # The same allowance as signing in, so guessing is no faster with two routes.
    limited(request, "recover", 30, 60)
    verifier = secrets.token_urlsafe(32)
    with database() as connection:
        still_allowed(connection, auth)
        if not same_secret(lock_account(connection, auth.account)["recovery_hash"], body.key, auth.account):
            raise HTTPException(422, "wrong_key")
        connection.execute("DELETE FROM recovery_changes WHERE expires_at <= now()")
        row = connection.execute("""INSERT INTO recovery_changes VALUES (%s, %s, now() + interval '30 minutes')
            ON CONFLICT (account_id) DO UPDATE SET recovery_hash = excluded.recovery_hash, expires_at = excluded.expires_at
            RETURNING expires_at AS expires""", (auth.account, digest(verifier))).fetchone()
    return {"recoveryKey": f"prk1.{auth.account.hex}.{verifier}", **row}


@app.post("/v1/recovery/confirm")
def confirm_key_change(body: RecoveryBody, request: Request, auth: Engineer):
    """Puts the new key in place and ends all access the old one gave, in one transaction.
    The caller has just shown both keys, so it gets a new session."""
    limited(request, "recover", 30, 60)
    with database() as connection:
        still_allowed(connection, auth)
        change = connection.execute("""DELETE FROM recovery_changes WHERE account_id = %s AND expires_at > now()
            RETURNING recovery_hash""", (auth.account,)).fetchone()
        if not change:
            raise HTTPException(409, "change_expired")
        if not same_secret(change["recovery_hash"], body.key, auth.account):
            # Raising undoes the delete, so a slip while typing can be corrected.
            raise HTTPException(422, "wrong_key")
        connection.execute("UPDATE accounts SET recovery_hash = %s WHERE id = %s", (change["recovery_hash"], auth.account))
        names = end_access(connection, auth.account)
        return {**session(connection, auth.account), "computers": names}


@app.delete("/v1/session", status_code=204)
def sign_out(auth: Auth):
    with database() as connection:
        connection.execute("DELETE FROM sessions WHERE token_hash = %s", (auth.token_hash,))
        if auth.agent:
            disconnect(connection, auth.account, auth.agent["id"])
    return Response(status_code=204)


@app.get("/v1/session")
def current_session(auth: Auth):
    return {"accountID": str(auth.account), "role": "agent" if auth.agent else "engineer",
            "name": auth.agent["name"] if auth.agent else None, "expires": auth.expires}


@app.post("/v1/agents", status_code=201)
def create_agent(body: AgentBody, auth: Engineer):
    with database() as connection:
        still_allowed(connection, auth)
        return connect(connection, auth.account, body.name, body.previous)


@app.get("/v1/agents")
def list_agents(auth: Engineer):
    with database() as connection:
        return connection.execute("""SELECT id, name, created_at AS created, expires_at AS expires FROM agents
            WHERE account_id = %s AND expires_at > now() ORDER BY created_at, id""", (auth.account,)).fetchall()


@app.delete("/v1/agents/{agent_id}", status_code=204)
def revoke_agent(agent_id: UUID, auth: Engineer):
    with database() as connection:
        disconnect(connection, auth.account, agent_id)
    return Response(status_code=204)


@app.get("/v1/workspace")
def get_workspace(auth: Auth):
    with database() as connection:
        return snapshot(connection, auth.account)


@app.post("/v1/purchases")
def record_purchase(body: PurchaseBody, auth: Engineer, via: Via = None):
    account_id = auth.account
    spend(account_id, body)
    with database() as connection:
        cmd = Receive(id=body.id, type="receive", partID=body.partID, quantity=str(body.quantity),
                      lineIDs=body.lineIDs, paid=body.paid, currency=body.currency)
        Ledger(connection, account_id, via=via).execute(cmd)
        # Keep the prototype table current so a rollback still shows this purchase.
        connection.execute("""INSERT INTO purchases (account_id, id, part_id, quantity)
                              VALUES (%s, %s, %s, %s) ON CONFLICT DO NOTHING""",
                           (account_id, body.id, body.partID, body.quantity))
        return snapshot(connection, account_id)


def reader(connection, owner):
    connection.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY")
    return Ledger(connection, owner)


@app.get("/v1/snapshot")
def ledger_snapshot(auth: Auth):
    with database() as connection:
        return reader(connection, auth.account).snapshot()


@app.get("/v1/changes")
def changes(auth: Auth, after: Annotated[int, Query(ge=0, le=2**63-1)],
            limit: Annotated[int, Query(ge=1, le=200)] = 100):
    with database() as connection:
        return reader(connection, auth.account).changes(after, limit)


@app.post("/v1/commands")
def command(body: Commands, auth: Auth, via: Via = None):
    if auth.agent and not isinstance(body, AGENT_COMMANDS):
        raise HTTPException(403, "engineer_required")
    spend(auth.account, body)
    with database() as connection:
        event = Ledger(connection, auth.account, agent=auth.agent, via=via).execute(body)
        if isinstance(body, DeleteProject):
            # Same transaction: no message can reach a thread for a project that no longer exists.
            unbind_project(connection, auth.account, body.projectID)
            connection.execute("DELETE FROM model_bundles WHERE account_id = %s AND id = %s", (auth.account, body.projectID))
        return event


@app.get("/v1/export")
def export_workspace(auth: Auth):
    with database() as connection:
        ledger = reader(connection, auth.account)
        result = ledger.snapshot()
        result["events"] = ledger.changes(0, result["cursor"])["events"]
    return JSONResponse(result, headers={"Content-Disposition": 'attachment; filename="partrun.json"'})


# Imported last: the relay routes use the helpers above.
from relay import listen, router as relay_router, unbind_project  # noqa: E402
from computers import connect, disconnect, end_access, router as computer_router  # noqa: E402
from bundles import router as bundle_router  # noqa: E402

app.include_router(relay_router)
app.include_router(computer_router)
app.include_router(bundle_router)
