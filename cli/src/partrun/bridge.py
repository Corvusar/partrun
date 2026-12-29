"""The workstation relay: pairing, the checkout allowlist, and the loop that carries messages to the agent.

The journal is written before each step that can't be repeated. After a crash the
relay looks for the message in the agent's saved history instead of sending it
again. When it can't find it, the message becomes `uncertain`, and the engineer decides.
"""
import json
import math
import os
import platform
import sqlite3
import sys
import time
from datetime import datetime
from pathlib import Path
from uuid import uuid4

import typer

try:
    import fcntl
except ImportError:  # Windows
    fcntl = None

from partrun.api import CONNECT, Client, Problem, check_origin, saved_credentials
from partrun.codex import AgentError, Busy, Codex, Gone

WAIT = 25
# Seconds between checks on a busy thread or a turn still running elsewhere.
BUSY_RETRY = float(os.environ.get("PARTRUN_BRIDGE_RETRY", 15))
# How long the agent waits for the engineer to answer a question or approval before it is declined.
ASK_SECONDS = int(os.environ.get("PARTRUN_BRIDGE_ASK_SECONDS", 600))
FINAL = {"completed": "completed", "failed": "failed", "interrupted": "interrupted"}
# Worth waiting out: the server restarting, a proxy error or a rate limit.
TRANSIENT = {"offline", "server_error", "rate_limited", "daily_limit", "old_server"}


def home():
    return Path(typer.get_app_dir("partrun"))


def config_path():
    return home() / "bridge.json"


def load_config():
    try:
        config = json.loads(config_path().read_text())
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as error:
        raise Problem(f"Can't read {config_path()}. Pair again with: partrun bridge pair CODE", "not_paired") from error
    config.setdefault("checkouts", [])
    config.setdefault("bindings", {})
    return config


def require_config():
    """The relay's settings. A connected computer collects its access to messages the first time,
    and again after the engineer has switched them off and on."""
    config = load_config()
    if config and allowed(config):
        return config
    saved = saved_credentials()
    if not saved:
        raise Problem(f"This computer isn't connected. {CONNECT}", "signed_out")
    with Client(saved["server"], saved["token"], via="bridge") as client:
        result = client.call("POST", "v1/computers/messages")
    config = {"checkouts": [], **(config or {}), "server": saved["server"], "hostID": result["hostID"],
              "token": result["token"], "computer": True, "bindings": {}}
    save_config(config)
    return config


def allowed(config):
    try:
        with host_client(config) as client:
            client.call("GET", "v1/bridge/projects")
    except Problem as problem:
        # Out of reach says nothing about the token. The relay waits for the server itself.
        return problem.code != "signed_out"
    return True


def forget():
    for name in ("bridge.json", "bridge.db", "bridge.db-wal", "bridge.db-shm"):
        (home() / name).unlink(missing_ok=True)


def save_config(config):
    path = config_path()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    scratch = path.with_name(f".{path.name}.{os.getpid()}")
    try:
        with open(os.open(scratch, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as file:
            json.dump(config, file, indent=2)
        os.replace(scratch, path)
    finally:
        scratch.unlink(missing_ok=True)


def canonical(path):
    return str(Path(path).expanduser().resolve(strict=True))


def host_client(config):
    return Client(config["server"], config["token"], via="bridge")


class Revoked(Exception):
    pass


# The journal

class Journal:
    def __init__(self, path):
        self.db = sqlite3.connect(path, isolation_level=None)
        self.db.row_factory = sqlite3.Row
        self.db.executescript("""
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=FULL;
            CREATE TABLE IF NOT EXISTS messages (
                id TEXT PRIMARY KEY, attempt INTEGER NOT NULL, binding TEXT NOT NULL, text TEXT NOT NULL,
                state TEXT NOT NULL, turn TEXT, retry_at REAL NOT NULL DEFAULT 0, created REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS outbox (seq INTEGER PRIMARY KEY AUTOINCREMENT, event TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS reported (message TEXT, attempt INTEGER, item TEXT,
                PRIMARY KEY (message, attempt, item));
        """)
        if "photo" not in {row["name"] for row in self.db.execute("PRAGMA table_info(messages)")}:
            self.db.execute("ALTER TABLE messages ADD COLUMN photo INTEGER NOT NULL DEFAULT 0")

    def get(self, ident):
        return self.db.execute("SELECT * FROM messages WHERE id = ?", (ident,)).fetchone()

    def accept(self, message, state):
        self.db.execute("""INSERT INTO messages (id, attempt, binding, text, state, created, photo)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (id) DO UPDATE SET attempt = excluded.attempt, binding = excluded.binding, text = excluded.text,
            state = excluded.state, turn = NULL, retry_at = 0, photo = excluded.photo""",
            (message["id"], message["attempt"], message["bindingID"], message["text"], state, time.time(),
             int(bool(message.get("photo")))))

    def move(self, ident, state, turn=None, retry_at=0, event=None):
        """Change a message and queue its report in one transaction."""
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            self.db.execute("UPDATE messages SET state = ?, turn = COALESCE(?, turn), retry_at = ? WHERE id = ?",
                            (state, turn, retry_at, ident))
            if event:
                self.db.execute("INSERT INTO outbox (event) VALUES (?)", (json.dumps(event),))

    def report(self, message, event, item=None):
        """Queue an event once per item, so a replay after a crash doesn't repeat it."""
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            if item:
                if self.db.execute("INSERT OR IGNORE INTO reported VALUES (?, ?, ?)",
                                   (message["id"], message["attempt"], item)).rowcount == 0:
                    return
            self.db.execute("INSERT INTO outbox (event) VALUES (?)", (json.dumps(event),))

    def pending(self, limit=50):
        return self.db.execute("SELECT seq, event FROM outbox ORDER BY seq LIMIT ?", (limit,)).fetchall()

    def sent(self, last):
        self.db.execute("DELETE FROM outbox WHERE seq <= ?", (last,))

    def open(self):
        return self.db.execute("""SELECT * FROM messages WHERE state IN ('new', 'waiting', 'sending', 'running', 'checking')
            ORDER BY created, id""").fetchall()


def client_id(message):
    # Saved with the turn in the agent's history, which is how the relay finds it again.
    return f"partrun-{message['id']}-{message['attempt']}"


# The loop

class Relay:
    def __init__(self, config, journal=None, agent=None, log=None):
        self.config = config
        self.journal = journal or Journal(home() / "bridge.db")
        self.agent = agent or Codex()
        self.log = log or (lambda text: print(f"{datetime.now():%H:%M:%S} {text}", file=sys.stderr, flush=True))
        self.client = host_client(config)
        self.bindings = {}
        self.offline_since = None
        self.checked = 0
        self.cut_off = False

    # Talking to the server

    def call(self, method, path, body=None, timeout=None):
        try:
            return self.client.call(method, path, body, timeout=timeout)
        except Problem as problem:
            if problem.code == "signed_out":
                raise Revoked() from problem
            if problem.code in TRANSIENT:
                raise Problem("offline", "offline") from problem
            raise

    def event(self, message, kind, **fields):
        return {"id": str(uuid4()), "kind": kind, "message": message["id"], **fields}

    def status(self, message, state, **fields):
        return self.event(message, "status", attempt=message["attempt"], state=state, **fields)

    def flush(self):
        """Send queued reports in order. Returns False while the server is out of reach."""
        while rows := self.journal.pending():
            events = [json.loads(r["event"]) for r in rows]
            try:
                results = self.post(events)
            except Problem as problem:
                if problem.code != "offline":
                    raise
                if self.offline_since is None:
                    self.offline_since = time.monotonic()
                    self.log("Server out of reach. Reports wait on this machine.")
                return False
            if self.offline_since is not None:
                self.offline_since = None
                self.log("Back online.")
            for item in results:
                if not item["ok"]:
                    # The engineer cancelled, or a newer attempt replaced this one. The server keeps its version.
                    self.log(f"Server kept its version of a message: {item['code']}.")
            self.journal.sent(rows[-1]["seq"])
        return True

    def post(self, events):
        try:
            return self.call("POST", "v1/bridge/events", {"events": events})["results"]
        except Problem as problem:
            if problem.code != "invalid_request":
                raise
        # One report the server can't read must not hold up the rest.
        results = []
        for event in events:
            try:
                results += self.call("POST", "v1/bridge/events", {"events": [event]})["results"]
            except Problem as problem:
                if problem.code != "invalid_request":
                    raise
                results.append({"id": event["id"], "ok": False, "code": "invalid_request"})
        return results

    def claim(self, message):
        """Ask the server for the right to send. Returns its answer, or None while it is out of reach."""
        if not self.flush():
            return None
        try:
            return self.post([self.status(message, "sending")])[0]
        except Problem as problem:
            if problem.code == "offline":
                return None
            raise

    # Inbox

    def sync(self, inbox):
        self.bindings = {b["id"]: b for b in inbox["bindings"]}
        listed = set()
        for message in inbox["messages"]:
            listed.add(message["id"])
            local = self.journal.get(message["id"])
            if local and local["attempt"] >= message["attempt"]:
                continue
            if message["state"] in ("queued", "delivered", "waiting"):
                self.journal.accept(message, "new")
                if message["state"] == "queued":
                    self.journal.report(message, self.status(message, "delivered"))
            elif message["state"] == "uncertain":
                self.journal.accept(message, "uncertain")
            else:
                # The server says this was sent but the journal has no record: look in the history.
                self.journal.accept(message, "checking")
        for local in self.journal.open():
            if local["state"] in ("new", "waiting") and local["id"] not in listed:
                self.journal.move(local["id"], "dropped")

    def next(self):
        now = time.time()
        for message in self.journal.open():
            if message["state"] == "new" or (message["state"] in ("waiting", "checking", "running") and message["retry_at"] <= now):
                return message
        return None

    def idle(self):
        """How long the inbox may hold the request: until a new message, or the next retry is due."""
        due = [m["retry_at"] for m in self.journal.open() if m["state"] in ("waiting", "checking", "running")]
        return max(0, min(WAIT, math.ceil(min(due) - time.time()))) if due else WAIT

    def run(self):
        self.log(f"Relay running on {self.config['server']}. Ctrl-C stops it.")
        delay = 1
        while True:
            try:
                self.flush()
                wait = 0 if self.next() else self.idle()
                inbox = self.call("GET", f"v1/bridge/inbox?wait={wait}", timeout=WAIT + 15)
                self.sync(inbox)
                delay = 1
                while (work := self.next()) is not None:
                    self.handle(work)
                    self.flush()
                # Unsubscribing leaves the thread held for another minute. Exiting hands it back to the desktop now.
                self.agent.reset()
            except Problem as problem:
                if problem.code != "offline":
                    raise
                self.flush()
                time.sleep(delay)
                delay = min(delay * 2, 30)

    # One message

    def handle(self, message):
        if message["state"] in ("checking", "running"):
            return self.reconcile(message)
        # Read again each time, so what the engineer allows, removes or binds while this runs counts at once.
        self.config = load_config() or self.config
        binding = self.bindings.get(message["binding"])
        local = self.config["bindings"].get(message["binding"])
        if binding is None:
            return self.journal.move(message["id"], "dropped")
        if local is None or local["checkout"] not in self.config["checkouts"] or not Path(local["checkout"]).is_dir():
            self.log(f"{binding['project']}: the checkout isn't on this machine's allowlist. Bind it again here.")
            return self.journal.move(message["id"], "done", event=self.status(message, "failed", reason="checkout_not_allowed"))
        try:
            thread = self.agent.thread(binding["threadID"])
        except AgentError as error:
            self.log(f"{binding['project']}: the agent can't read the thread ({error}).")
            return self.journal.move(message["id"], "done", event=self.status(message, "failed", reason="thread_missing"))
        except Gone:
            return self.later(message, "Codex stopped answering. Trying again shortly.")
        if canonical_or_none(thread["cwd"]) != local["checkout"]:
            self.log(f"{binding['project']}: the thread now belongs to another folder. Bind it again.")
            return self.journal.move(message["id"], "done", event=self.status(message, "failed", reason="thread_mismatch"))
        try:
            with self.agent.session(binding["threadID"], local["checkout"]) as session:
                self.send(message, binding, session, local["checkout"])
        except Busy:
            if message["state"] != "waiting":
                self.log(f"{binding['project']}: the thread is open in another Codex window. "
                         "Waiting for its turn to end. Close or switch away from the chat if this lasts.")
            event = self.status(message, "waiting", reason="writer_busy") if message["state"] != "waiting" else None
            self.journal.move(message["id"], "waiting", retry_at=time.time() + BUSY_RETRY, event=event)
        except Gone:
            current = self.journal.get(message["id"])
            if current["state"] in ("sending", "running"):
                self.agent.reset()
                self.reconcile(current)
            else:
                self.later(message, "Codex stopped answering. Trying again shortly.")
        except AgentError as error:
            current = self.journal.get(message["id"])
            if current["state"] == "sending":
                self.log(f"{binding['project']}: Codex refused the message ({error}).")
                self.journal.move(message["id"], "done", event=self.status(message, "failed", reason="agent_refused"))
            else:
                self.later(message, f"Codex returned an error ({error}). Trying again shortly.")

    def later(self, message, text):
        self.log(text)
        self.agent.reset()
        state = message["state"] if message["state"] in ("waiting", "checking", "running") else "waiting"
        self.journal.move(message["id"], state, retry_at=time.time() + BUSY_RETRY)

    def photo(self, message):
        """Saves the message's photo where only this user can read it. None when it has none or it's gone."""
        if not message["photo"]:
            return None
        try:
            response = self.client.http.get(f"{self.client.origin}/v1/bridge/messages/{message['id']}/photo")
        except Exception as error:
            if type(error).__module__.startswith("httpx"):
                raise Problem("offline", "offline") from error
            raise
        if response.status_code == 401:
            raise Revoked()
        if response.status_code == 404:
            return False
        if not response.is_success or response.headers.get("content-type") != "image/jpeg":
            raise Problem("offline", "offline")
        folder = home() / "photos"
        folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        path = folder / f"{message['id']}.jpg"
        with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as file:
            file.write(response.content)
        return path

    def send(self, message, binding, session, checkout):
        photo = self.photo(message)
        if photo is False:
            # The engineer cancelled it, and the server dropped the photo with it.
            return self.journal.move(message["id"], "dropped")
        try:
            self.deliver(message, binding, session, checkout, photo)
        finally:
            if photo:
                photo.unlink(missing_ok=True)

    def deliver(self, message, binding, session, checkout, photo):
        claimed = self.claim(message)
        if claimed is None:
            raise Problem("offline", "offline")
        if not claimed["ok"]:
            if claimed.get("state") in ("sending", "running"):
                # An earlier run of this relay claimed it and stopped before writing that down.
                return self.journal.move(message["id"], "checking")
            # The engineer cancelled, or a newer attempt replaced this one.
            return self.journal.move(message["id"], "dropped")
        # Written before the request, so a crash from here on is reconciled instead of sent twice.
        self.journal.move(message["id"], "sending")
        turn = session.start(client_id(message), message["text"], photo)
        self.journal.move(message["id"], "running", turn=turn, event=self.status(message, "running", turnID=turn))
        self.log(f"{binding['project']}: sent. Codex is working.")
        asks = Asks(self, message, checkout)
        status = session.follow(turn, lambda event: self.item(message, event), self.revoked, asks)
        self.finish(message, binding["project"], status)

    def finish(self, message, project, status):
        state = FINAL.get(status, "failed")
        self.journal.move(message["id"], "done", event=self.status(message, state))
        self.log(f"{project}: {state}.")

    def item(self, message, event):
        kind, key = event.pop("kind"), event.pop("item", None)
        if kind == "agent":
            body = self.event(message, "agent", text=event["text"])
        else:
            body = self.event(message, "activity", item=event["type"], status=event["status"],
                              **({"files": event["files"]} if "files" in event else {}))
        self.journal.report(message, body, f"{key}:{event.get('status', 'text')}" if key else None)

    def revoked(self):
        """Checked while a turn runs. Stops the turn when the engineer revokes this workstation."""
        if self.cut_off:
            return True
        now = time.monotonic()
        if now - self.checked < 2:
            return False
        self.checked = now
        try:
            self.flush()
        except Revoked:
            self.log("This workstation was revoked. Stopping the turn.")
            self.cut_off = True
            return True
        return False

    def reconcile(self, message):
        """Find a message the relay may have sent, in the agent's own history."""
        binding = self.bindings.get(message["binding"]) or {}
        thread = binding.get("threadID")
        project = binding.get("project", "A project")
        if not thread:
            return self.journal.move(message["id"], "dropped")
        try:
            found = self.agent.find(thread, client_id(message))
        except (AgentError, Gone) as error:
            return self.later(message, f"{project}: can't read the thread to check delivery ({error}).")
        if found is None:
            self.log(f"{project}: can't confirm the message reached Codex. The engineer decides whether to send it again.")
            return self.journal.move(message["id"], "uncertain", event=self.status(message, "uncertain", reason="not_in_history"))
        if message["state"] != "running" or message["turn"] != found["id"]:
            self.journal.move(message["id"], "running", turn=found["id"],
                              event=self.status(message, "running", turnID=found["id"]))
        for event in found["items"]:
            self.item(message, event)
        if found["status"] in FINAL:
            return self.finish(message, project, found["status"])
        # Still running somewhere. Look again later rather than start another turn.
        self.journal.move(message["id"], "running", retry_at=time.time() + BUSY_RETRY)

    def recover(self):
        """At start: anything that was mid-send when the relay stopped gets checked against the history."""
        for message in self.journal.open():
            if message["state"] == "sending":
                self.journal.move(message["id"], "checking")


class Asks:
    """Questions and approvals from one turn, on their way to the engineer and back."""

    def __init__(self, relay, message, checkout):
        self.relay, self.message, self.checkout = relay, message, Path(checkout)
        self.deadlines = {}
        self.polled = 0

    def open(self, ask):
        key = str(uuid4())
        self.deadlines[key] = time.monotonic() + ASK_SECONDS
        fields = {"type": ask["type"], "expiresIn": ASK_SECONDS}
        if ask["type"] == "question":
            fields["questions"] = [{
                "id": q["id"][:64], "header": q["header"][:100], "question": q["question"][:1000] or "?",
                "options": [{"label": o["label"][:200], "description": o["description"][:500]} for o in q["options"][:10]],
                "other": q["other"]} for q in ask["questions"][:5]]
        elif ask["type"] == "command":
            fields |= {"command": ask["command"][:1000], "folder": self.relative(ask.get("cwd"))}
        else:
            fields["files"] = [self.relative(f)[:300] for f in ask["files"][:50]]
        if ask.get("reason"):
            fields["reason"] = ask["reason"][:1000]
        self.relay.journal.report(self.message, self.relay.event(self.message, "request", request=key, **fields))
        self.relay.log("Codex is asking the engineer. Waiting for the answer.")
        try:
            self.relay.flush()
        except Revoked:
            self.relay.cut_off = True
        return key

    def relative(self, path):
        """A path as the engineer knows it: inside the checkout, never the rest of this machine."""
        if not path:
            return self.checkout.name
        try:
            inside = Path(path).resolve().relative_to(self.checkout)
        except (OSError, ValueError):
            return Path(path).name
        return str(Path(self.checkout.name) / inside)

    def poll(self):
        now = time.monotonic()
        if not self.deadlines or now - self.polled < 1.5:
            return {}
        self.polled = now
        answers = {}
        try:
            inbox = self.relay.call("GET", "v1/bridge/inbox")
            answers = {r["id"]: r["answer"] for r in inbox["requests"] if r["id"] in self.deadlines}
        except Revoked:
            self.relay.cut_off = True
        except Problem as problem:
            if problem.code != "offline":
                raise
        for key, deadline in self.deadlines.items():
            if key not in answers and now > deadline:
                answers[key] = None
        for key, answer in answers.items():
            self.finish(key, "applied" if answer else "expired")
        return answers

    def close(self, key):
        if key in self.deadlines:
            self.finish(key, "expired")

    def finish(self, key, state):
        del self.deadlines[key]
        self.relay.journal.report(self.message, self.relay.event(self.message, "resolved", request=key, state=state))
        self.relay.log("Answer passed to Codex." if state == "applied" else "The question expired. Codex was told no.")


def canonical_or_none(path):
    try:
        return canonical(path)
    except (OSError, RuntimeError):
        return None


def only_one():
    """Two relays would share one journal and take each other's messages for ones lost in a crash.
    The system lets go of the lock when this process ends, however it ends."""
    if fcntl is None:
        return None
    lock = open(home() / "bridge.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as error:
        lock.close()
        raise Problem("The relay is already running on this computer.", "already_running") from error
    return lock


def open_relay(config, agent=None):
    home().mkdir(parents=True, exist_ok=True, mode=0o700)
    lock = only_one()
    relay = Relay(config, agent=agent)
    relay.lock = lock
    relay.recover()
    return relay


def pair(server, code, name):
    with Client(check_origin(server), via="bridge") as client:
        return client.call("POST", "v1/bridge/pair", {"code": code, "name": name})


def unpair(config):
    with host_client(config) as client:
        try:
            client.call("DELETE", "v1/bridge/host")
        except Problem as problem:
            if problem.code != "signed_out":
                raise
