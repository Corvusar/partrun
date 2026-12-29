#!/usr/bin/env python3
"""Pair a workstation, bind a thread and relay messages through the real API to a stand-in Codex.

Covers the PR-08 acceptance: pairing and revocation, the checkout allowlist, a busy
writer, a cancelled message, crashes before and after the turn reaches the agent,
a relay killed mid-turn, a dropped server connection, and a thread mismatch.
No Codex usage: tools/fake-codex.py plays the App Server.

Needs DATABASE_URL to name an empty partrun_test_* database, and `pip install -e cli`.
"""
import base64
import importlib.util
import fcntl
import json
import os
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import pty
import select
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from uuid import uuid4

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("ledger_checks", root / "tools/check-ledger.py")
ledger_checks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ledger_checks)
PARTRUN = [sys.executable, "-m", "partrun"]
ROBOT = "Robot V2"


class Proxy:
    """Stands between the relay and the server, so the test can cut the connection."""

    def __init__(self, port):
        self.target, self.down, self.open = port, False, []
        self.sock = socket.create_server(("127.0.0.1", 0))
        self.origin = f"http://127.0.0.1:{self.sock.getsockname()[1]}"
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            client, _ = self.sock.accept()
            if self.down:
                client.close()
                continue
            upstream = socket.create_connection(("127.0.0.1", self.target))
            self.open += [client, upstream]
            for a, b in ((client, upstream), (upstream, client)):
                threading.Thread(target=self.pipe, args=(a, b), daemon=True).start()

    @staticmethod
    def pipe(a, b):
        try:
            while data := a.recv(65536):
                b.sendall(data)
        except OSError:
            pass
        finally:
            for s in (a, b):
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

    def cut(self):
        self.down = True
        for s in self.open:
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        self.open = []


def run(origin, home):
    port = int(origin.rsplit(":", 1)[1])
    proxy = Proxy(port)
    checkout, other = home / "rover", home / "other"
    checkout.mkdir()
    other.mkdir()
    state_file = home / "codex.json"
    env = {k: v for k, v in os.environ.items() if not k.startswith(("PARTRUN_", "FAKE_CODEX"))}
    env |= {"HOME": str(home), "XDG_CONFIG_HOME": str(home / "config"), "COLUMNS": "200",
            "PARTRUN_CODEX": f"{sys.executable} {root / 'tools/fake-codex.py'}",
            "FAKE_CODEX_STATE": str(state_file), "PARTRUN_BRIDGE_RETRY": "1",
            "PARTRUN_BRIDGE_ASK_SECONDS": "30"}

    def codex(**changes):
        # The same lock as tools/fake-codex.py, so a save from a running fake can't undo this.
        with open(f"{state_file}.lock", "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            state = json.loads(state_file.read_text()) if state_file.exists() else {}
            state.update(changes)
            scratch = state_file.with_suffix(".tmp")
            scratch.write_text(json.dumps(state))
            scratch.replace(state_file)
        return state

    codex(threads={
        "thr-rover-0001": {"cwd": str(checkout), "name": "Rover build", "turns": []},
        "thr-rover-0002": {"cwd": str(checkout), "name": "Rover wiring", "turns": []},
        "thr-other-0001": {"cwd": str(other), "name": "Elsewhere", "turns": []},
    })

    def http(method, path, body=None, token=None, status=200):
        request = Request(f"{origin}/v1/{path}", method=method, data=None if body is None else json.dumps(body).encode(),
                          headers={"Content-Type": "application/json", "Authorization": f"Bearer {token or ''}",
                                   "X-PartRun-Device": str(uuid4())})
        try:
            response = urlopen(request, timeout=40)
        except HTTPError as error:
            response = error
        with response:
            data = response.read()
            assert response.status == status, (method, path, response.status, status, data)
            return json.loads(data) if data else None

    def cli(*args, code=0):
        result = subprocess.run([*PARTRUN, *args], env=env, text=True, capture_output=True, timeout=60)
        assert result.returncode == code, (args, result.returncode, result.stdout, result.stderr)
        return result.stdout if code == 0 else result.stderr

    def terminal(*args, answers, code=0):
        pid, fd = pty.fork()
        if pid == 0:
            os.execvpe(PARTRUN[0], [*PARTRUN, *args], env)
        output, waiting = "", list(answers)
        while select.select([fd], [], [], 60)[0]:
            try:
                data = os.read(fd, 4096)
            except OSError:
                break
            if not data:
                break
            output += data.decode()
            if waiting and waiting[0][0] in output:
                os.write(fd, (waiting.pop(0)[1] + "\n").encode())
        os.close(fd)
        result = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
        assert result == code and not waiting, (args, result, output)
        return output

    relay = {"process": None, "log": home / "relay.log"}

    def start():
        log = open(relay["log"], "a")
        relay["process"] = subprocess.Popen([*PARTRUN, "bridge", "run"], env=env, stdout=log, stderr=log)

    def stop(sig=signal.SIGINT):
        relay["process"].send_signal(sig)
        relay["process"].wait(15)

    def until(check, seconds=30, what="condition"):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if result := check():
                return result
            time.sleep(.2)
        raise AssertionError(f"timed out waiting for {what}\n{relay['log'].read_text()}")

    account = http("POST", "accounts", status=201)
    key, engineer = account["recoveryKey"], account["token"]
    prompt = "Recovery key"
    terminal("login", "--server", origin, "--name", "Reader", answers=[(prompt, key)])
    agent = http("POST", "agents", {"name": "Some agent"}, engineer, 201)["token"]
    projects = {p["name"]: p["id"] for p in http("GET", "snapshot", token=engineer)["projects"]}
    robot = projects[ROBOT]

    def message(text, status=201):
        return http("POST", "messages", {"id": str(uuid4()), "projectID": robot, "text": text}, engineer, status)

    def state_of(ident):
        return {m["id"]: m for m in http("GET", f"messages?project={robot}&limit=200", token=engineer)}[ident]["state"]

    def reach(ident, state, seconds=30):
        return until(lambda: state_of(ident) == state, seconds, f"{ident[:8]} to be {state}")

    def events(ident):
        return [e for e in http("GET", "relay?after=0&limit=200", token=engineer)["events"] if e["messageID"] == ident]

    def turns(client):
        state = json.loads(state_file.read_text())
        return [t for th in state["threads"].values() for t in th["turns"]
                if any(i.get("clientId", "").startswith(f"partrun-{client}") for i in t["items"])]

    # Pairing
    http("POST", "pairings", token=agent, status=403)
    http("POST", "pairings", token=engineer, status=201)
    shown = terminal("hosts", "--pair", answers=[(prompt, key)])
    code = shown.split("Pairing code ")[1].split(",")[0]
    assert "wrong, used or expired" in cli("bridge", "pair", "ABCD-EFGH", "--server", proxy.origin, "--yes", code=1)
    assert "--yes" in cli("bridge", "pair", code, "--server", proxy.origin, code=1)
    assert http("GET", "hosts", token=engineer) == []
    code = http("POST", "pairings", token=engineer, status=201)["code"]
    paired = terminal("bridge", "pair", code.lower().replace("-", ""), "--server", proxy.origin, "--name", "Test box",
                      answers=[("Pair this workstation", "y")])
    assert "CNC Prototype, Robot V2" in paired
    http("POST", "bridge/pair", {"code": code, "name": "Again"}, status=401)
    assert "already paired" in cli("bridge", "pair", code, "--server", proxy.origin, "--yes", code=1)
    saved = home / "config/partrun/bridge.json"
    assert saved.stat().st_mode & 0o777 == 0o600
    host_token = json.loads(saved.read_text())["token"]
    http("GET", "snapshot", token=host_token, status=401)
    http("POST", "messages", {"id": str(uuid4()), "projectID": robot, "text": "x"}, host_token, 401)
    http("GET", "bridge/inbox", token=agent, status=401)
    http("GET", "bridge/inbox", token=engineer, status=401)
    assert [h["name"] for h in http("GET", "hosts", token=engineer)] == ["Test box"]
    print("PASS pairing: single-use code, workstation confirmation, host token scope")

    # Allowlist and binding
    assert "isn't allowed yet" in cli("bridge", "bind", ROBOT, "--thread", "thr-rover-0001", "--checkout", str(checkout), code=1)
    cli("bridge", "allow", str(checkout))
    assert [t["id"] for t in json.loads(cli("bridge", "threads", str(checkout), "--json"))] == ["thr-rover-0001", "thr-rover-0002"]
    assert "works in" in cli("bridge", "bind", ROBOT, "--thread", "thr-other-0001", "--checkout", str(checkout), code=1)
    message("Too early", 409)
    cli("bridge", "bind", ROBOT, "--thread", "thr-rover-0001", "--checkout", str(checkout))
    bound = http("GET", "hosts", token=engineer)[0]["bindings"]
    assert [(b["project"], b["label"]) for b in bound] == [(ROBOT, "rover · Rover build")]
    second = http("POST", "bridge/pair", {"code": http("POST", "pairings", token=engineer, status=201)["code"],
                                          "name": "Other box"}, status=201)["token"]
    http("POST", "bridge/bindings", {"projectID": robot, "agent": "codex", "threadID": "x", "label": "x"}, second, 409)
    http("DELETE", "bridge/host", token=second, status=204)
    print("PASS allowlist, thread and checkout checks, one binding per project")

    # A message goes through
    start()
    first = message("Which bearing fits the wheel?")["id"]
    reach(first, "completed")
    kinds = [(e["kind"], e["body"].get("state") or e["body"].get("status")) for e in events(first)]
    assert kinds == [("message", None), ("status", "delivered"), ("status", "sending"), ("status", "running"),
                     ("activity", "started"), ("activity", "completed"),
                     ("agent", None), ("status", "completed")], kinds
    feed = json.dumps(events(first))
    assert "Reply to: Which bearing fits the wheel?" in feed
    assert "secret" not in feed and "PRIVATE" not in feed
    state = json.loads(state_file.read_text())
    assert state["starts"] == 1 and state["unsubscribes"] >= 1
    assert state["resumes"][-1] == {"threadId": "thr-rover-0001", "cwd": str(checkout), "excludeTurns": True}
    assert len(turns(f"{first}-1")) == 1
    assert http("GET", "hosts", token=engineer)[0]["online"] is True
    asked = terminal("ask", ROBOT, "Is the XT60 rated for 30 A?", answers=[(prompt, key)])
    assert "Reply to: Is the XT60 rated for 30 A?" in asked and "Done." in asked, asked
    shown = terminal("thread", ROBOT, answers=[(prompt, key)])
    assert "You: Which bearing fits the wheel?" in shown and "ran a command" in shown, shown
    print("PASS relay delivers, streams safe progress and releases the thread")

    def request_of(ident):
        return until(lambda: next((e["body"] for e in events(ident) if e["kind"] == "request"), None), 30,
                     f"a request from {ident[:8]}")

    def reply(ident):
        return [e["body"]["text"] for e in events(ident) if e["kind"] == "agent"]

    # A question, answered from the phone
    codex(mode="ask")
    asked = message("Which build?")["id"]
    question = request_of(asked)
    assert question["type"] == "question" and question["questions"][0]["options"][1]["label"] == "Outdoor"
    rid = question["requestID"]
    http("POST", f"requests/{rid}", {"answers": {"build": ["Outdoor"]}}, agent, 403)
    http("POST", f"requests/{rid}", {"answers": {"build": ["Sideways"]}}, engineer, 422)
    http("POST", f"requests/{rid}", {"answers": {"other": ["Outdoor"]}}, engineer, 422)
    http("POST", f"requests/{rid}", {"decision": "accept"}, engineer, 422)
    http("POST", f"requests/{rid}", {"answers": {"build": ["Outdoor"]}}, engineer)
    http("POST", f"requests/{rid}", {"answers": {"build": ["Indoor"]}}, engineer, 409)
    reach(asked, "completed")
    assert reply(asked) == ['Answers: {"build": {"answers": ["Outdoor"]}}'], reply(asked)
    states = [e["body"]["state"] for e in events(asked) if e["kind"] == "resolution"]
    assert states == ["answered", "applied"], states
    codex(mode="ask")
    later = message("Which build, again?")["id"]
    http("POST", f"requests/{request_of(later)['requestID']}", {"decision": "later"}, engineer)
    reach(later, "completed")
    assert "I need to check" in reply(later)[0]
    print("PASS a question reaches the phone, and only a valid answer goes back to the agent")

    # Approvals: allow once, decline, and expiry
    codex(mode="approve")
    allowed = message("Flash it")["id"]
    approval = request_of(allowed)
    assert (approval["type"], approval["command"], approval["folder"]) == ("command", "make flash", "rover/firmware")
    assert approval["reason"] == "Flash the board"
    http("POST", f"requests/{approval['requestID']}", {"decision": "acceptForSession"}, engineer, 422)
    http("POST", f"requests/{approval['requestID']}", {"decision": "accept"}, engineer)
    reach(allowed, "completed")
    assert reply(allowed) == ["Command decision: accept"]
    codex(mode="approve")
    denied = message("Flash it again")["id"]
    http("POST", f"requests/{request_of(denied)['requestID']}", {"decision": "decline"}, engineer)
    reach(denied, "completed")
    assert reply(denied) == ["Command decision: decline"]
    assert ("activity", "declined") in [(e["kind"], e["body"].get("status")) for e in events(denied)]
    codex(mode="approve")
    ignored = message("Nobody answers")["id"]
    stale = request_of(ignored)["requestID"]
    reach(ignored, "completed", 60)
    assert reply(ignored) == ["Command decision: decline"]
    assert [e["body"]["state"] for e in events(ignored) if e["kind"] == "resolution"] == ["expired"]
    http("POST", f"requests/{stale}", {"decision": "accept"}, engineer, 409)
    print("PASS allow once, decline, and an unanswered approval expires as declined")

    # A photo loses its metadata, reaches the agent, and leaves the server afterwards
    def segment(marker, body):
        return bytes([0xFF, marker]) + (len(body) + 2).to_bytes(2, "big") + body
    jpeg = (b"\xff\xd8" + segment(0xE0, b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00")
            + segment(0xE1, b"Exif\x00\x00GPS 41.0256N 28.9744E") + segment(0xFE, b"taken at home")
            + segment(0xE2, b"ICC_PROFILE\x00\x01\x01profile") + segment(0xDB, b"\x00" + bytes(64))
            + b"\xff\xda\x00\x08\x01\x01\x00\x00\x3f\x00" + b"pixels" * 50 + b"\xff\xd9")
    encoded = base64.b64encode(jpeg).decode()
    http("POST", "messages", {"id": str(uuid4()), "projectID": robot, "text": "x", "photo": "bm90IGEganBlZw=="},
         engineer, 422)
    pictured = http("POST", "messages", {"id": str(uuid4()), "projectID": robot, "text": "Will this fit?",
                                         "photo": encoded}, engineer, 201)
    assert pictured["photo"] is True
    reach(pictured["id"], "completed")
    seen = json.loads(state_file.read_text())["photo"]
    assert seen["exif"] is False and seen["bytes"] < len(jpeg) and not Path(seen["path"]).exists()
    assert reply(pictured["id"])[0].endswith(f"(photo, {seen['bytes']} bytes)")
    http("GET", f"bridge/messages/{pictured['id']}/photo", token=host_token, status=404)
    print("PASS photos lose location and comments, reach the agent, and are deleted after the turn")

    # A message written for one binding never reaches another
    binding = http("GET", "hosts", token=engineer)[0]["bindings"][0]["id"]
    http("POST", "messages", {"id": str(uuid4()), "projectID": robot, "text": "x", "bindingID": str(uuid4())},
         engineer, 409)
    expected = http("POST", "messages", {"id": str(uuid4()), "projectID": robot, "text": "Same thread",
                                         "bindingID": binding}, engineer, 201)
    reach(expected["id"], "completed")
    print("PASS a message queued for an old binding is refused")

    # The desktop holds the thread
    codex(mode="busy")
    busy = message("Are you free?")["id"]
    reach(busy, "waiting")
    assert events(busy)[-1]["body"].get("reason") == "writer_busy"
    time.sleep(2.5)
    assert state_of(busy) == "waiting" and not turns(busy)
    assert len([e for e in events(busy) if e["body"].get("state") == "waiting"]) == 1
    codex(mode="normal")
    reach(busy, "completed")
    assert len(turns(busy)) == 1
    print("PASS waits for the current writer without a second turn, then delivers")

    # Cancelled before the relay saw it
    stop()
    withdrawn = message("Never mind")["id"]
    http("POST", f"messages/{withdrawn}/cancel", token=engineer)
    http("POST", f"messages/{withdrawn}/cancel", token=engineer, status=409)
    start()
    after = message("After the cancel")["id"]
    reach(after, "completed")
    assert state_of(withdrawn) == "cancelled" and not turns(withdrawn)
    print("PASS a cancelled message never reaches the agent")

    # Codex dies after the turn reached it: found in history, not sent again
    codex(mode="die_after")
    landed = message("Crash after recording")["id"]
    reach(landed, "interrupted")
    assert len(turns(landed)) == 1
    assert [e["body"]["state"] for e in events(landed) if e["kind"] == "status"] == [
        "delivered", "sending", "running", "interrupted"]

    # Codex dies before the turn reached it: uncertain until the engineer decides
    starts = json.loads(state_file.read_text())["starts"]
    codex(mode="die_before")
    lost = message("Crash before recording")["id"]
    reach(lost, "uncertain")
    assert not turns(lost) and json.loads(state_file.read_text())["starts"] == starts + 1
    time.sleep(2.5)
    assert state_of(lost) == "uncertain" and not turns(lost)
    http("POST", f"messages/{lost}/resend", token=agent, status=403)
    terminal("thread", ROBOT, "--resend", lost[:8], answers=[(prompt, key), ("Send it again?", "y")])
    reach(lost, "completed")
    assert len(turns(f"{lost}-2")) == 1 and not turns(f"{lost}-1")
    # The server says a message was claimed, but the journal never saw it: check, never send
    stop()
    orphan = message("Claimed by a lost journal")["id"]
    claim = [{"id": str(uuid4()), "kind": "status", "message": orphan, "attempt": 1, "state": state}
             for state in ("delivered", "sending")]
    assert all(r["ok"] for r in http("POST", "bridge/events", {"events": claim}, host_token)["results"])
    start()
    reach(orphan, "uncertain")
    assert not turns(orphan)
    http("POST", f"messages/{orphan}/cancel", token=engineer)
    print("PASS a crash is reconciled from history; uncertain delivery waits for the engineer")

    # The relay is killed mid-turn and restarted
    codex(mode="slow", slow=3)
    killed = message("Long job")["id"]
    reach(killed, "running")
    stop(signal.SIGKILL)
    until(lambda: turns(killed) and turns(killed)[0]["status"] == "completed", 15, "the turn to finish without the relay")
    start()
    reach(killed, "completed")
    assert len(turns(killed)) == 1
    assert [e["body"]["text"] for e in events(killed) if e["kind"] == "agent"] == ["Reply to: Long job"]
    print("PASS a restarted relay reports the turn it lost track of, once")

    # The server connection drops mid-turn
    codex(mode="slow", slow=3)
    dropped = message("Through the outage")["id"]
    reach(dropped, "running")
    proxy.cut()
    until(lambda: turns(dropped) and turns(dropped)[0]["status"] == "completed", 15, "the turn to finish offline")
    time.sleep(1)
    proxy.down = False
    reach(dropped, "completed", 60)
    assert len(turns(dropped)) == 1
    assert [e["kind"] for e in events(dropped)].count("agent") == 1
    print("PASS reports wait out a dropped connection and arrive once")

    # The thread moved, or the binding changed
    state = codex()
    state["threads"]["thr-rover-0001"]["cwd"] = str(other)
    codex(**state)
    moved = message("Wrong folder")["id"]
    reach(moved, "failed")
    assert events(moved)[-1]["body"]["reason"] == "thread_mismatch" and not turns(moved)
    state["threads"]["thr-rover-0001"]["cwd"] = str(checkout)
    codex(threads=state["threads"])
    stop()
    queued = message("Meant for the first thread")["id"]
    cli("bridge", "bind", ROBOT, "--thread", "thr-rover-0002", "--checkout", str(checkout))
    assert state_of(queued) == "cancelled"
    assert events(queued)[-1]["body"]["reason"] == "thread_changed"
    print("PASS thread mismatch fails, and rebinding cancels what was queued for the old thread")

    # Deleting a project unbinds it and cancels what was queued for it
    cnc = projects["CNC Prototype"]
    http("POST", "bridge/bindings", {"projectID": cnc, "agent": "codex", "threadID": "thr-other-0001",
                                     "label": "other"}, host_token, 201)
    doomed = http("POST", "messages", {"id": str(uuid4()), "projectID": cnc, "text": "Soon gone"}, engineer, 201)["id"]
    http("POST", "commands", {"type": "deleteProject", "id": str(uuid4()), "projectID": cnc}, engineer)
    assert {m["id"]: m for m in http("GET", f"messages?project={cnc}", token=engineer)}[doomed]["state"] == "cancelled"
    assert [b["project"] for b in http("GET", "hosts", token=engineer)[0]["bindings"]] == [ROBOT]
    http("POST", "bridge/bindings", {"projectID": cnc, "agent": "codex", "threadID": "thr-other-0001",
                                     "label": "other"}, host_token, 404)
    assert [p["name"] for p in http("GET", "bridge/projects", token=host_token)] == [ROBOT]
    print("PASS deleting a project unbinds it and cancels its queued messages")

    # Revocation stops a running turn and the relay
    start()
    codex(mode="slow", slow=20)
    last = message("Revoke me")["id"]
    reach(last, "running")
    host = http("GET", "hosts", token=engineer)[0]["id"]
    terminal("hosts", "--revoke", host[:8], answers=[(prompt, key)])
    assert relay["process"].wait(20) == 3
    assert state_of(last) == "interrupted"
    until(lambda: turns(last)[0]["status"] == "interrupted", 10, "the turn to be interrupted")
    http("GET", "bridge/inbox", token=host_token, status=401)
    message("Anyone there?", 409)
    assert "Messages are off" in cli("bridge", "status", code=1)
    assert http("GET", "hosts", token=engineer) == []
    print("PASS revocation interrupts the turn, stops the relay and unbinds its threads")

    # A connected computer needs no second code: the engineer switches messages on, and it collects its access once.
    def reader():
        return next(c for c in http("GET", "computers", token=engineer) if c["name"] == "Reader")

    def switch(on):
        http("PATCH", f"computers/{reader()['id']}", {"messages": on}, engineer, 204)

    bom_token = json.loads((home / "config/partrun/credentials.json").read_text())["token"]
    assert not reader()["messages"] and reader()["hostID"] is None
    http("PATCH", f"computers/{reader()['id']}", {"messages": True}, bom_token, 403)
    http("POST", "computers/messages", token=bom_token, status=403)
    http("POST", "computers/messages", token=engineer, status=403)
    switch(True)
    codex(mode="normal")
    cli("bridge", "status")  # The checkout allowed earlier is still allowed.
    cli("bridge", "bind", ROBOT, "--thread", "thr-rover-0001", "--checkout", str(checkout))
    linked = json.loads(saved.read_text())["token"]
    assert linked not in (host_token, bom_token) and saved.stat().st_mode & 0o777 == 0o600
    assert reader()["hostID"] == http("GET", "hosts", token=engineer)[0]["id"]
    # Anything else that holds the BOM token is too late, and that token still can't send messages.
    http("POST", "computers/messages", token=bom_token, status=409)
    http("POST", "messages", {"id": str(uuid4()), "projectID": robot, "text": "x"}, bom_token, 403)
    start()
    reach(message("Connected with one code")["id"], "completed")
    assert "already running" in cli("bridge", "run", code=1)
    # What changes on this computer while the relay runs counts from the next message.
    cli("bridge", "allow", str(checkout), "--remove")
    reach(message("Not in there any more")["id"], "failed")
    cli("bridge", "allow", str(checkout))
    cli("bridge", "bind", ROBOT, "--thread", "thr-rover-0002", "--checkout", str(checkout))
    reach(message("In the other thread")["id"], "completed")
    cli("bridge", "bind", ROBOT, "--thread", "thr-rover-0001", "--checkout", str(checkout))
    assert reader()["online"]
    # Renewing the computer's access leaves the running relay and its thread alone.
    cli("login", http("POST", "computers/code", token=engineer, status=201)["code"], "--server", origin,
        "--name", "Reader", "--yes")
    assert reader()["messages"] and json.loads(saved.read_text())["token"] == linked
    reach(message("Still here after renewing")["id"], "completed")
    switch(False)
    assert relay["process"].wait(40) == 3
    http("GET", "bridge/inbox", token=linked, status=401)
    assert "Messages are off" in cli("bridge", "status", code=1) and "CNC" not in cli("projects")
    switch(True)
    assert json.loads(cli("bridge", "status", "--json"))["checkouts"] == [str(checkout)]
    # Disconnecting the computer ends both kinds of access.
    linked, bom_token = (json.loads((home / "config/partrun" / n).read_text())["token"]
                         for n in ("bridge.json", "credentials.json"))
    http("DELETE", f"computers/{reader()['id']}", token=engineer, status=204)
    http("GET", "bridge/inbox", token=linked, status=401)
    http("GET", "snapshot", token=bom_token, status=401)
    assert "partrun login CODE" in cli("bridge", "status", code=3)
    # One paired with its own code is listed too, and can only be disconnected.
    ledger_checks.main.windows.clear()
    box = http("POST", "bridge/pair", {"code": http("POST", "pairings", token=engineer, status=201)["code"],
                                 "name": "Old box"}, status=201)["token"]
    # One waiting request per computer: a newer one replaces it. Waiting holds no database connection.
    with ThreadPoolExecutor(12) as pool:
        first = pool.submit(http, "GET", "bridge/inbox?wait=25", token=box, status=429)
        until(lambda: len(ledger_checks.relay_polls()) > 0, 5, "the first poll")
        began = time.monotonic()
        last = pool.submit(http, "GET", "bridge/inbox?wait=3", token=box)
        first.result(5)
        for _ in range(20):
            http("GET", "workspace", token=engineer)
        with ledger_checks.main.database() as db:
            assert db.execute("""SELECT count(*) AS n FROM pg_stat_activity
                WHERE datname = current_database() AND query ILIKE 'LISTEN%'""").fetchone()["n"] == 1
        assert last.result(10)["name"] == "Old box" and time.monotonic() - began >= 2.5
    until(lambda: not ledger_checks.relay_polls(), 5, "no poll left behind")
    # Losing the one listening connection costs seconds, not the wake-ups after it.
    with ledger_checks.main.database() as db:
        db.execute("""SELECT pg_terminate_backend(pid) FROM pg_stat_activity
            WHERE datname = current_database() AND query ILIKE 'LISTEN%'""")
    time.sleep(3)
    with ThreadPoolExecutor(1) as pool:
        waiting = pool.submit(http, "GET", "bridge/inbox?wait=20", token=box, status=401)
        until(lambda: len(ledger_checks.relay_polls()) > 0, 5, "the poll")
        began = time.monotonic()
        http("DELETE", f"computers/{next(c['id'] for c in http('GET', 'computers', token=engineer) if c['name'] == 'Old box')}",
             token=engineer, status=204)
        waiting.result(5)
        assert time.monotonic() - began < 5
    print("PASS one waiting request per computer, without a database connection, and after losing the listener")
    http("POST", "bridge/pair", {"code": http("POST", "pairings", token=engineer, status=201)["code"],
                                 "name": "Old box"}, status=201)
    old = next(c for c in http("GET", "computers", token=engineer) if c["name"] == "Old box")
    assert (old["access"], old["messages"], old["hostID"]) == (False, True, old["id"])
    http("DELETE", f"computers/{old['id']}", token=engineer, status=204)
    assert "Old box" not in [c["name"] for c in http("GET", "computers", token=engineer)]
    # Signing out here takes the message access with it.
    cli("login", http("POST", "computers/code", token=engineer, status=201)["code"], "--server", origin,
        "--name", "Reader", "--yes")
    switch(True)
    cli("bridge", "status")
    cli("logout")
    assert not saved.exists() and http("GET", "hosts", token=engineer) == []
    print("PASS messages on a connected computer: off by default, collected once, renewed, switched off, disconnected")

    # Replacing the recovery key does the same to every workstation at once, in the middle of a turn.
    cli("login", http("POST", "computers/code", token=engineer, status=201)["code"], "--server", origin,
        "--name", "Reader", "--yes")
    switch(True)
    cli("bridge", "status")
    cli("bridge", "allow", str(checkout))
    cli("bridge", "bind", ROBOT, "--thread", "thr-rover-0001", "--checkout", str(checkout))
    linked = json.loads(saved.read_text())["token"]
    http("POST", "bridge/pair", {"code": http("POST", "pairings", token=engineer, status=201)["code"],
                                 "name": "Old box"}, status=201)
    start()
    codex(mode="slow", slow=20)
    running = message("Halfway there")["id"]
    reach(running, "running")
    after = message("Behind it")["id"]
    ledger_checks.main.windows.clear()
    replaced = http("POST", "recovery", {"key": key}, engineer, 201)["recoveryKey"]
    listed = sorted(c["name"] for c in http("GET", "computers", token=engineer))
    assert {"Old box", "Reader"} < set(listed)
    assert state_of(running) == "running"
    done = http("POST", "recovery/confirm", {"key": replaced}, engineer)
    assert sorted(done["computers"]) == listed, (done["computers"], listed)
    http("GET", "hosts", token=engineer, status=401)
    engineer, key = done["token"], replaced
    assert relay["process"].wait(20) == 3
    until(lambda: turns(running)[0]["status"] == "interrupted", 10, "the turn to be interrupted")
    assert (state_of(running), state_of(after)) == ("interrupted", "cancelled")
    http("GET", "bridge/inbox", token=linked, status=401)
    assert http("GET", "hosts", token=engineer) == [] and http("GET", "computers", token=engineer) == []
    message("Anyone there?", 409)
    print("PASS a replaced recovery key stops running turns and every workstation at once")


if __name__ == "__main__":
    with ledger_checks.serve() as (origin, _), tempfile.TemporaryDirectory() as home:
        run(origin, Path(home))
