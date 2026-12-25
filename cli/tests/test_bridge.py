import json
import time

from partrun.bridge import Journal, Relay, client_id
from partrun.codex import describe

CONFIG = {"server": "http://127.0.0.1:9", "token": "x" * 43, "name": "box", "checkouts": [], "bindings": {}}


def relay(tmp_path):
    return Relay(CONFIG, journal=Journal(tmp_path / "bridge.db"), agent=object(), log=lambda _: None)


def message(ident="m1", state="queued", attempt=1):
    return {"id": ident, "bindingID": "b1", "text": "hello", "state": state, "attempt": attempt, "turnID": None}


def outbox(r):
    return [json.loads(row["event"]) for row in r.journal.pending()]


def test_describe_keeps_commands_and_output_on_the_host():
    command = {"type": "commandExecution", "id": "c1", "status": "failed", "command": "cat ~/.ssh/id_ed25519",
               "aggregatedOutput": "PRIVATE"}
    assert describe(command, True) == {"kind": "activity", "item": "c1", "type": "command", "status": "failed"}
    assert describe({"type": "fileChange", "id": "f1", "status": "completed", "changes": [{}, {}]}, True)["files"] == 2
    assert describe({"type": "agentMessage", "id": "a1", "text": "  Use 608-2RS.  "}, True)["text"] == "Use 608-2RS."
    assert describe({"type": "agentMessage", "id": "a1", "text": "partial"}, False) is None
    assert describe({"type": "reasoning", "id": "r1"}, True) is None
    assert describe({"type": "userMessage", "id": "u1"}, True) is None


def test_client_id_changes_with_each_attempt():
    assert client_id({"id": "m1", "attempt": 2}) == "partrun-m1-2"


def test_new_message_is_reported_delivered_once(tmp_path):
    r = relay(tmp_path)
    inbox = {"bindings": [], "messages": [message()]}
    r.sync(inbox)
    r.sync(inbox)
    assert [e["state"] for e in outbox(r)] == ["delivered"]
    assert r.journal.get("m1")["state"] == "new"


def test_sent_message_without_a_journal_entry_is_checked_not_sent(tmp_path):
    r = relay(tmp_path)
    r.sync({"bindings": [], "messages": [message(state="running")]})
    assert r.journal.get("m1")["state"] == "checking"
    assert outbox(r) == []


def test_resend_replaces_the_uncertain_attempt(tmp_path):
    r = relay(tmp_path)
    r.sync({"bindings": [], "messages": [message(state="uncertain")]})
    assert r.journal.get("m1")["state"] == "uncertain" and r.next() is None
    r.sync({"bindings": [], "messages": [message(state="queued", attempt=2)]})
    assert dict(r.journal.get("m1"))["attempt"] == 2 and r.next()["state"] == "new"


def test_message_withdrawn_on_the_server_is_dropped(tmp_path):
    r = relay(tmp_path)
    r.sync({"bindings": [], "messages": [message()]})
    r.sync({"bindings": [], "messages": []})
    assert r.journal.get("m1")["state"] == "dropped" and r.next() is None


def test_item_reports_are_not_repeated_after_a_replay(tmp_path):
    r = relay(tmp_path)
    r.sync({"bindings": [], "messages": [message()]})
    local = r.journal.get("m1")
    for _ in range(2):
        r.item(local, {"kind": "agent", "item": "a1", "text": "Use 608-2RS."})
        r.item(local, {"kind": "activity", "item": "c1", "type": "command", "status": "declined"})
    assert [e["kind"] for e in outbox(r)] == ["status", "agent", "activity"]


def test_inbox_wait_ends_when_a_retry_is_due(tmp_path):
    r = relay(tmp_path)
    assert r.idle() == 25
    r.sync({"bindings": [], "messages": [message()]})
    r.journal.move("m1", "waiting", retry_at=time.time() + 5)
    assert 3 <= r.idle() <= 5
