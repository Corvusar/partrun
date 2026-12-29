#!/usr/bin/env python3
"""Hold one request open at its worst moment, let another overlap it, and check what both leave behind.

Each check names the two sides. The first runs in a transaction that stays open while the second starts.
Needs DATABASE_URL to name an empty partrun_test_* database.
"""
import gzip
import os
from pathlib import Path
import sys
import threading
from types import SimpleNamespace
from uuid import uuid4

import psycopg

NAME = psycopg.conninfo.conninfo_to_dict(os.environ.get("DATABASE_URL", "")).get("dbname", "")
if not NAME.startswith("partrun_test_"):
    sys.exit("DATABASE_URL must name a partrun_test_* database.")
os.environ |= {"PARTRUN_MODEL_STORAGE_MB": "1", "PARTRUN_ACCOUNTS_PER_DEVICE": "1000"}
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "server"))

from fastapi import HTTPException  # noqa: E402

import main  # noqa: E402
import bundles  # noqa: E402
import computers  # noqa: E402
import ledger  # noqa: E402
import relay  # noqa: E402

PHONE = SimpleNamespace(client=SimpleNamespace(host="127.0.0.1"))


class Overlap:
    """Runs `work` while the caller's transaction is still open."""

    def __init__(self, work, *args):
        self.result = self.error = None

        def run():
            try:
                self.result = work(*args)
            except Exception as error:
                self.error = error
        self.thread = threading.Thread(target=run, daemon=True)
        self.thread.start()
        # Long enough to reach the lock it has to wait for, or to finish when there is none.
        self.thread.join(0.4)

    def end(self):
        self.thread.join(20)
        assert not self.thread.is_alive(), "still waiting after 20 seconds"
        return self

    def refused(self, code):
        self.end()
        detail = self.error.detail if isinstance(self.error, HTTPException) else self.error
        return code == (detail.get("code") if isinstance(detail, dict) else detail)

    def fine(self):
        self.end()
        if self.error:
            raise self.error
        return self.result


class Workshop:
    """One account with a connected computer that relays messages for one project."""

    def __init__(self):
        login = main.create_account(PHONE, uuid4())
        self.auth = main.login_required(f"Bearer {login['token']}")
        self.project = self.command(type="project", name="Rover")
        self.agent = main.create_agent(main.AgentBody(name="Workshop PC"), self.auth)
        self.computer = main.login_required(f"Bearer {self.agent['token']}")
        computers.switch_messages(self.agent["id"], computers.ComputerBody(messages=True), self.auth)

    def command(self, **fields):
        ident = uuid4()
        body = main.CommandBody.validate_python({"id": str(ident), **fields})
        main.command(body, self.auth)
        return ident

    def relay(self):
        self.host = relay.host_required(f"Bearer {computers.collect_messages(self.computer)['token']}")
        self.binding = self.bind(self.project)["id"]
        return self

    def bind(self, project, thread="thread-1"):
        return relay.bind(relay.BindBody(projectID=project, agent="codex", threadID=thread, label="Rover"), self.host)

    def send(self, text="Hello"):
        return relay.send_message(relay.MessageBody(id=uuid4(), projectID=self.project, text=text), self.auth)

    def report(self, message, connection=None, **fields):
        batch = relay.EventBatch.model_validate({"events": [{"id": str(uuid4()), "message": str(message), **fields}]})
        if connection:
            return relay.apply_event(connection, self.host, batch.events[0])
        return relay.report(batch, self.host)["results"][0]

    def running(self):
        message = self.send()["id"]
        for state in ("sending", "running"):
            assert self.report(message, kind="status", attempt=1, state=state)["ok"]
        return message

    def ask(self, message):
        request = uuid4()
        assert self.report(message, kind="request", request=str(request), type="command", expiresIn=600, command="ls")["ok"]
        return request

    def one(self, query, *args):
        with main.database() as connection:
            return connection.execute(query, args).fetchone()


def reply_and_question_overlap():
    """The phone reads the transcript while an earlier event is still being saved."""
    shop = Workshop().relay()
    message = shop.running()
    start = relay.relay_feed(shop.auth, None)["cursor"]
    with main.database() as slow:
        assert shop.report(message, slow, kind="agent", text="First")["ok"]
        later = Overlap(shop.send, "Second")
        reading = Overlap(relay.relay_feed, shop.auth, start, 100)
    later.fine()
    first = reading.fine()
    rest = relay.relay_feed(shop.auth, first["cursor"], 100)
    texts = {e["body"].get("text") for e in first["events"] + rest["events"]}
    assert {"First", "Second"} <= texts, f"the phone never sees {({'First', 'Second'} - texts)}"


def message_sent_while_thread_is_unbound():
    shop = Workshop().relay()
    with main.database() as slow:
        relay.unbind(slow, shop.auth.account, shop.binding, shop.host.id, "unbound")
        sending = Overlap(shop.send)
    assert sending.refused("not_bound"), "a message waits forever on a thread that is gone"


def message_resent_while_thread_is_unbound():
    shop = Workshop().relay()
    message = shop.running()
    assert shop.report(message, kind="status", attempt=1, state="uncertain")["ok"]
    with main.database() as slow:
        slow.execute("UPDATE bindings SET removed_at = now() WHERE id = %s", (shop.binding,))
        relay.close(slow, shop.auth.account, "binding_id = %s AND state IN ('queued','delivered','waiting')",
                    (shop.binding,), "cancelled", "unbound")
        again = Overlap(relay.resend_message, message, shop.auth)
    again.end()
    state = shop.one("SELECT state FROM relay_messages WHERE id = %s", message)["state"]
    assert state != "queued", "a resent message waits forever on a thread that is gone"


def answer_given_as_the_turn_ends():
    shop = Workshop().relay()
    message = shop.running()
    request = shop.ask(message)
    with main.database() as slow:
        slow.execute("SET LOCAL deadlock_timeout = '10s'")
        # The host is reporting on this message, and is about to close what it asked.
        slow.execute("SELECT 1 FROM relay_messages WHERE id = %s FOR NO KEY UPDATE", (message,))
        assert shop.report(message, slow, kind="agent", text="Done")["ok"]
        answering = Overlap(relay.answer_request, request, relay.AnswerBody(decision="accept"), shop.auth)
        assert shop.report(message, slow, kind="status", attempt=1, state="completed")["ok"]
    answering.end()
    assert not isinstance(answering.error, psycopg.Error), f"the answer failed: {answering.error}"


def status_reported_as_the_thread_is_unbound():
    shop = Workshop().relay()
    message = shop.send()["id"]
    with main.database() as slow:
        slow.execute("SET LOCAL deadlock_timeout = '10s'")
        slow.execute("SELECT 1 FROM relay_messages WHERE id = %s FOR NO KEY UPDATE", (message,))
        unbinding = Overlap(relay.engineer_unbind, shop.binding, shop.auth)
        assert shop.report(message, slow, kind="status", attempt=1, state="delivered")["ok"]
    unbinding.end()
    assert not isinstance(unbinding.error, psycopg.Error), f"unbinding failed: {unbinding.error}"
    assert shop.one("SELECT state FROM relay_messages WHERE id = %s", message)["state"] == "cancelled"


def computer_disconnected_as_it_collects_access():
    shop = Workshop()
    with main.database() as slow:
        main.still_allowed(slow, shop.computer)
        token = relay.add_host(slow, shop.auth.account, "Workshop PC", shop.agent["id"])["token"]
        gone = Overlap(computers.disconnect_computer, shop.agent["id"], shop.auth)
    gone.fine()
    try:
        relay.host_required(f"Bearer {token}")
    except HTTPException:
        return
    raise AssertionError("a disconnected computer can still take messages")


def bound_as_the_project_is_deleted():
    shop = Workshop().relay()
    other = shop.command(type="project", name="Boat")
    with main.database() as slow:
        ledger.Ledger(slow, shop.auth.account).execute(ledger.DeleteProject(id=uuid4(), type="deleteProject", projectID=other))
        relay.unbind_project(slow, shop.auth.account, other)
        binding = Overlap(shop.bind, other)
    assert binding.refused("record_missing"), "a thread is bound to a deleted project"


def bundle(size):
    """Something the size of a model. What it draws doesn't matter here."""
    return os.urandom(size)


def upload(shop, project, data):
    with main.database() as connection:
        connection.execute("""INSERT INTO model_bundles (account_id, id, sha256, size, gz, meshes, instances)
            VALUES (%s, %s, %s, %s, %s, 1, 1)""", (shop.auth.account, project, "a" * 64, len(data), data))


def model_uploaded_as_the_project_is_deleted():
    shop = Workshop()
    data, bundles.check = gzip.compress(b"model"), lambda data: {"meshes": [1], "instances": [1]}
    with main.database() as slow:
        ledger.Ledger(slow, shop.auth.account).execute(
            ledger.DeleteProject(id=uuid4(), type="deleteProject", projectID=shop.project))
        slow.execute("DELETE FROM model_bundles WHERE account_id = %s AND id = %s", (shop.auth.account, shop.project))
        storing = Overlap(bundles.store, shop.auth.account, shop.project, data, None)
    assert storing.refused("project_deleted"), "a deleted project keeps a model nobody can see or delete"


def room_made_as_the_phone_drops_its_copy():
    shop = Workshop()
    upload(shop, shop.project, bundle(700_000))
    bundles.keep_model(shop.project, bundles.KeptBody(sha256="a" * 64, kept=True), shop.auth)
    other = shop.command(type="project", name="Boat")
    with main.database() as slow:
        slow.execute("UPDATE model_bundles SET kept_at = NULL WHERE account_id = %s AND id = %s",
                     (shop.auth.account, shop.project))
        storing = Overlap(bundles.store, shop.auth.account, other, bundle(700_000), None)
    assert storing.refused("storage_full"), "the server dropped the last copy of a model"


CHECKS = [reply_and_question_overlap, message_sent_while_thread_is_unbound, message_resent_while_thread_is_unbound,
          answer_given_as_the_turn_ends, status_reported_as_the_thread_is_unbound,
          computer_disconnected_as_it_collects_access, bound_as_the_project_is_deleted,
          model_uploaded_as_the_project_is_deleted, room_made_as_the_phone_drops_its_copy]


def run():
    from pydantic import TypeAdapter
    main.CommandBody = TypeAdapter(main.Commands)
    with main.database() as connection:
        connection.execute((Path(main.__file__).with_name("schema.sql")).read_text())
        main.migrate(connection)
    failed = 0
    for check in CHECKS:
        try:
            check()
            print("ok    ", check.__name__.replace("_", " "))
        except (AssertionError, HTTPException, psycopg.Error) as error:
            failed += 1
            print("FAILED", check.__name__.replace("_", " "), "-", str(error).splitlines()[0])
    if failed:
        sys.exit(f"{failed} of {len(CHECKS)} overlaps went wrong.")
    print(f"All {len(CHECKS)} overlaps hold.")


if __name__ == "__main__":
    run()
