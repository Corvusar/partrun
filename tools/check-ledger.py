#!/usr/bin/env python3
"""Integration fixtures. Requires an empty, disposable partrun_test_* PostgreSQL database."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import importlib.util
import json
import os
from pathlib import Path
import socket
import sys
import threading
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from uuid import uuid4

import uvicorn

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "server"))
import main
from ledger import TABLES

os.environ["PARTRUN_SAMPLE_DATA"] = "1"

spec = importlib.util.spec_from_file_location("compat", root / "tools/check-api.py")
compat = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compat)


def check_empty(origin):
    os.environ["PARTRUN_SAMPLE_DATA"] = "0"
    request = Request(origin + "/v1/accounts", data=b"", method="POST", headers={"X-PartRun-Device": str(uuid4())})
    with urlopen(request, timeout=10) as response:
        token = json.load(response)["token"]
    os.environ["PARTRUN_SAMPLE_DATA"] = "1"
    with urlopen(Request(origin + "/v1/workspace", headers={"Authorization": "Bearer " + token}), timeout=10) as response:
        assert json.load(response) == {"parts": [], "projects": [], "proposals": [], "shops": [], "stops": [], "builds": [],
                                       "features": ["prices", "tags", "recovery", "storage"]}
    print("PASS new accounts start empty")


def check_limits(origin):
    """What a stranger can use up: accounts, sign-in windows and records."""
    def call(path, body=None, method="POST", **headers):
        request = Request(f"{origin}/v1/{path}", data=None if body is None else json.dumps(body).encode(), method=method,
                          headers={"Content-Type": "application/json", **{k.replace("_", "-"): v for k, v in headers.items()}})
        try:
            with urlopen(request, timeout=20) as response:
                return response.status, json.load(response)
        except HTTPError as error:
            return error.code, json.loads(error.read() or b"null")

    def create(device=None):
        main.windows.clear()
        return call("accounts", X_PartRun_Device=device or str(uuid4()))
    phone = str(uuid4())
    # Six at once: still only two.
    with ThreadPoolExecutor(6) as pool:
        results = sorted(status for status, _ in pool.map(lambda _: create(phone), range(6)))
    assert results == [201, 201, 429, 429, 429, 429], results
    assert create(phone) == (429, {"detail": "too_many_accounts"}) and create()[0] == 201
    with main.database() as db:
        stored = db.execute("SELECT device FROM signups").fetchall()
        assert phone.encode() not in b"".join(bytes(r["device"]) for r in stored)
        db.execute("UPDATE signups SET created_at = now() - interval '25 hours'")
    assert create(phone)[0] == 201
    with main.database() as db:
        assert db.execute("SELECT count(*) AS n FROM signups").fetchone()["n"] == 1
    # Many phones behind one address are fine. Made-up devices still share the server's limit.
    assert [create()[0] for _ in range(25)] == [201] * 25
    os.environ["PARTRUN_ACCOUNTS_PER_DAY"] = "28"
    assert [create()[0] for _ in range(2)] == [201, 201] and create() == (429, {"detail": "signups_full"})
    del os.environ["PARTRUN_ACCOUNTS_PER_DAY"]
    assert call("accounts") == (400, {"detail": "device_required"})
    os.environ["PARTRUN_SIGNUP"] = "closed"
    assert create() == (403, {"detail": "signup_closed"})
    del os.environ["PARTRUN_SIGNUP"]

    class Ask:
        def __init__(self, host):
            self.client = type("Client", (), {"host": host})
    assert main.address(Ask("2001:db8:1:2::1")) == main.address(Ask("2001:db8:1:2:ffff::9")) != main.address(Ask("2001:db8:1:3::1"))
    assert main.address(Ask("::ffff:192.0.2.7")) == "192.0.2.7"
    # A full table forgets old visitors instead of refusing new ones.
    main.windows.clear()
    kept, main.WINDOWS = main.WINDOWS, 16
    for i in range(40):
        main.limited(Ask(f"192.0.2.{i}"), "test", 1, 60)
    assert len(main.windows) <= 16
    main.WINDOWS = kept
    main.windows.clear()

    token = create()[1]["token"]
    project = {"type": "project", "name": "Big"}
    kept, main.DAILY_BYTES = main.DAILY_BYTES, 400
    results = [call("commands", {**project, "id": str(uuid4()), "name": f"Big {i}"}, Authorization=f"Bearer {token}") for i in range(12)]
    assert results[0][0] == 200 and results[-1] == (429, {"detail": "daily_limit"}), results
    with main.database() as db:
        db.execute("UPDATE daily_writes SET day = day - 1")
    assert call("commands", {**project, "id": str(uuid4()), "name": "Tomorrow"}, Authorization=f"Bearer {token}")[0] == 200
    main.DAILY_BYTES = kept
    print("PASS limits: accounts per device and server, closed sign-up, IPv6 networks, full windows, daily writes")


def relay_polls():
    import relay
    return relay.polls


def seed_legacy():
    with main.database() as db:
        name = db.execute("SELECT current_database() AS db").fetchone()["db"]
        if not name.startswith("partrun_test_") or db.execute(
            "SELECT 1 FROM pg_tables WHERE schemaname='public'").fetchone():
            raise SystemExit("Use an empty partrun_test_* database")
        schema = (root / "server/schema.sql").read_text()
        db.execute(schema.split("-- Additive migration.")[0])
        owner, purchase = uuid4(), uuid4()
        db.execute("INSERT INTO accounts VALUES (%s,'x')", (owner,))
        db.execute("INSERT INTO parts VALUES (%s,'sample','Sample','A','B')", (owner,))
        db.execute("INSERT INTO requirements VALUES (%s,'sample','Legacy',3)", (owner,))
        db.execute("INSERT INTO purchases VALUES (%s,%s,'sample',2,'2026-01-01T00:00:00Z')",
                   (owner, purchase))
        token = main.session(db, owner)["token"]
        db.execute(schema)
        main.migrate(db)
    return token, str(purchase)


def totals(tables):
    """Shopping totals computed the way an offline client would, from replayed records only."""
    result = {}
    for line in tables["demand"].values():
        held = [a for a in tables["allocations"].values() if a["line_id"] == line["id"]]
        reserved = sum(int(a["quantity"]) - int(a["installed"]) for a in held)
        installed = sum(int(a["installed"]) for a in held
                        if tables["receipts"][a["receipt_id"]]["part_id"] == line["part_id"])
        ordered = 0
        for order in tables["purchase_orders"].values():
            if order["line_id"] == line["id"] and order["part_id"] == line["part_id"] and not order["cancelled"]:
                ordered += int(order["quantity"]) - sum(
                    int(r["quantity"]) for r in tables["receipts"].values() if r["order_id"] == order["id"] and not any(
                        x["receipt_id"] == r["id"] for x in tables["receipt_reversals"].values()))
        open_demand = max(0, int(line["quantity"]) - reserved - installed)
        result[line["id"]] = {"reserved": reserved, "installed": installed, "incoming": min(ordered, open_demand),
                              "to_buy": max(0, open_demand - ordered)}
    return result


def run(origin, legacy, old_id):
    def request(path, body=None, status=200, token=None):
        req = Request(origin + "/v1/" + path, data=None if body is None else json.dumps(body).encode(),
                      headers={"Content-Type": "application/json", "X-PartRun-Device": str(uuid4()), "Authorization": f"Bearer {token or ''}"})
        try:
            response = urlopen(req, timeout=10)
        except HTTPError as error:
            response = error
        with response:
            assert response.status in (status if isinstance(status, tuple) else (status,)), (path, response.status, status)
            return json.load(response)

    def account():
        return request("accounts", {}, 201)["token"]

    request("purchases", {"id": old_id, "partID": "sample", "quantity": 2}, token=legacy)
    migrated = request("export", token=legacy)
    assert migrated["cursor"] == 1 and migrated["balances"][0]["to_buy"] == "1"
    assert migrated["receipts"][0]["created_at"].startswith("2026-01-01")
    assert migrated["events"][0]["actor"]["type"] == "migration"
    # A rollback to the prototype release writes only its own table.
    late = str(uuid4())
    with main.database() as db:
        db.execute("INSERT INTO purchases (account_id,id,part_id,quantity) VALUES (%s,%s,'sample',1)",
                   (migrated["workspaceID"], late))
        main.migrate(db)
        main.migrate(db)
    caught_up = request("export", token=legacy)
    assert [x["id"] for x in caught_up["receipts"]].count(late) == 1
    assert caught_up["cursor"] == 2 and caught_up["balances"][0]["to_buy"] == "0"
    live = str(uuid4())
    part = request("purchases", {"id": live, "partID": "sample", "quantity": 1}, token=legacy)["parts"][0]
    assert part["purchased"] == 4
    assert all(type(x) is int for x in (part["purchased"], part["requirements"][0]["quantity"]))
    with main.database() as db:
        assert db.execute("SELECT 1 FROM purchases WHERE id=%s", (live,)).fetchone()
    print("PASS migration, restart, old client replay, rollback, integer quantities")
    compat.check(origin)
    token, other = account(), account()

    def read(path="snapshot"):
        return request(path, token=token)

    def command(kind, **data):
        return {"type": kind, "id": str(uuid4()), **data}

    def send(cmd, status=200):
        return request("commands", cmd, status, token)

    def race(*commands):
        with ThreadPoolExecutor(max_workers=len(commands)) as pool:
            return list(pool.map(lambda c: request("commands", c, (200, 409), token), commands))

    for path in ("snapshot", "changes?after=0", "export"):
        request(path, status=401)
    initial = read()
    lines = [d for d in initial["demand"] if d["part_id"] == "bearing"]
    a, b = sorted(lines, key=lambda d: int(d["quantity"]), reverse=True)
    assert [a["quantity"], b["quantity"]] == ["3", "1"]
    source = "https://example.org/project/commit/abc#L2"

    def propose(line, qty, part="bearing"):
        return command("propose", lineID=line["id"], baseRevision=line["revision"],
                       partID=part, quantity=qty, agentRef="agent-1", source=source)

    change = propose(a, "5")
    request("commands", change, 404, other)
    send({**change, "actor": "admin"}, 422)
    send({**change, "quantity": "1.50"}, 422)
    send(change)
    assert read()["demand"] == initial["demand"]
    send(command("approve", proposalID=change["id"]))
    send(propose(a, "7"), 409)
    purchase = command("receive", quantity="4", partID="bearing")
    events = race(*([purchase] * 5))
    assert all(e == events[0] for e in events) and events[0]["cursor"] == 3
    send({**purchase, "quantity": "1"}, 409)
    after = read()
    assert len(after["receipts"]) == len(after["stock_movements"]) == 1
    assert sum(int(x["to_buy"]) for x in after["balances"] if x["part_id"] == "bearing") == 2
    assert request("changes?after=0", token=other)["events"] == []
    print("PASS tenant isolation, approval, 4 to 6 revision, five-way receipt race")

    # Two consumers cannot spend the same surplus unit.
    # Approval reserves free stock, so the surplus arrives after it.
    line = next(d for d in read()["demand"] if d["id"] == a["id"])
    increase = propose(line, "20")
    send(increase)
    send(command("approve", proposalID=increase["id"]))
    extra = command("receive", partID="bearing", lineID=b["id"], quantity="3")
    send(extra)
    free = read()
    reserved = sum(int(x["quantity"]) for x in free["allocations"] if x["receipt_id"] == extra["id"])
    spare = 3 - reserved
    def reserve():
        return command("allocate", receiptID=extra["id"], lineID=a["id"],
                       baseRevision=3, quantity=str(spare))
    results = race(reserve(), reserve())
    assert sum("cursor" in item for item in results) == 1
    assert any(item.get("detail") == "stock_unavailable" for item in results)
    line = next(d for d in read()["demand"] if d["id"] == a["id"])
    replace = propose(line, "6", "bolt")
    send(replace)
    send(command("approve", proposalID=replace["id"]))
    receipts = {x["id"]: x for x in read()["receipts"]}
    assert receipts[purchase["id"]]["review"] and receipts[extra["id"]]["review"]
    # Matching a stranded receipt to demand resolves its review.
    other_line = next(d for d in read()["balances"] if d["id"] == b["id"])
    if other_line["to_buy"] == "0":
        more = propose(other_line, str(int(other_line["quantity"]) + 1))
        send(more)
        send(command("approve", proposalID=more["id"]))
        other_line = next(d for d in read()["balances"] if d["id"] == b["id"])
    send(command("allocate", receiptID=extra["id"], lineID=b["id"],
                 baseRevision=other_line["revision"], quantity="1"))
    assert not next(x for x in read()["receipts"] if x["id"] == extra["id"])["review"]
    stale = command("receive", partID="bearing", lineID=a["id"], quantity="1")
    assert send(stale)["upserts"]["receipts"][0]["review"]
    assert not any(int(x["quantity"]) for x in read()["allocations"] if x["line_id"] == a["id"])
    print("PASS competing allocations and incompatible replacement")

    target = next(d for d in initial["demand"] if d["part_id"] == "connector")
    order = command("order", lineID=target["id"], baseRevision=1, quantity="4")
    send(order)
    def delivery():
        return command("receive", orderID=order["id"], partID="connector", quantity="2")
    send(delivery())
    def balance():
        return next(x for x in read()["balances"] if x["id"] == target["id"])
    assert [balance()[k] for k in ("incoming", "reserved", "to_buy")] == ["2", "2", "0"]
    send(command("cancel", orderID=order["id"]))
    send(delivery(), 409)
    assert balance()["to_buy"] == "2"
    print("PASS order, partial receipt, cancellation")

    exported = read("export")
    cursor, events = 0, []
    while cursor < exported["cursor"]:
        page = read(f"changes?after={cursor}&limit=2")
        assert page["version"] == 1 and page["head"] == exported["cursor"]
        assert cursor < page["cursor"] <= cursor + 2
        cursor = page["cursor"]
        events.extend(page["events"])
    assert events == exported["events"]
    assert [e["cursor"] for e in events] == list(range(1, cursor + 1))
    assert events[0]["command"]["source"] == source and events[0]["command"]["agentRef"] == "agent-1"
    assert events[1]["actor"]["id"] == initial["workspaceID"]
    assert read(f"changes?after={cursor}")["events"] == []
    request(f"changes?after={cursor+1}", status=409, token=token)
    replayed = {}
    for table in TABLES:
        state = replayed[table] = {r["id"]: r for r in initial[table]}
        for event in events:
            state.update({r["id"]: r for r in event["upserts"].get(table, [])})
        assert state == {r["id"]: r for r in exported[table]}, table
    assert totals(replayed) == {x["id"]: {k: int(x[k]) for k in ("reserved", "installed", "incoming", "to_buy")}
                                for x in exported["balances"]}
    print("PASS paged replay, shopping totals, cursor conflicts, snapshot equivalence, export provenance")

    # An offline purchase for a part no project wants any more.
    for line in [d for d in read()["demand"] if d["part_id"] == "connector"]:
        drop = propose(line, "0", "connector")
        send(drop)
        send(command("approve", proposalID=drop["id"]))
    request("purchases", {"id": str(uuid4()), "partID": "connector", "quantity": 1}, token=token)
    assert read("changes?after=" + str(read()["cursor"] - 1))["events"][0]["upserts"]["receipts"][0]["review"]
    print("PASS orphaned offline purchase flagged for review")

    def bearing(workspace):
        return next(p for p in workspace["parts"] if p["id"] == "bearing")

    token = other
    before = bearing(read("workspace"))
    targets = [r["lineID"] for r in before["requirements"]]
    assert len(targets) == 2
    body = {"id": str(uuid4()), "partID": "bearing", "quantity": 4, "lineIDs": targets}
    line = next(d for d in read()["demand"] if d["id"] == targets[0])
    change = propose(line, str(int(line["quantity"]) + 2))
    send(change)
    send(command("approve", proposalID=change["id"]))
    updated = bearing(request("purchases", body, token=token))
    assert sum(r["toBuy"] for r in updated["requirements"]) == 2
    assert updated["purchased"] == 4 and not updated["needsReview"]
    change = propose(next(d for d in read()["demand"] if d["id"] == targets[0]), "1", "bolt")
    send(change)
    send(command("approve", proposalID=change["id"]))
    held = {**body, "id": str(uuid4()), "quantity": 1}
    result = request("purchases", held, token=token)
    assert request("purchases", held, token=token) == result
    assert bearing(result)["needsReview"] and bearing(result)["purchased"] == 5
    assert not any(a["receipt_id"] == held["id"] for a in read()["allocations"])
    request("purchases", {**held, "lineIDs": [targets[1]]}, 409, token)
    print("PASS grouped iPhone receipt, stable scope, incompatible change and replay")



    baseline = read()
    project = command("project", name="Lab, West")
    send(project)
    send(project)
    send(command("project", name=" lab, west "), 409)
    first = command("addLine", projectID=project["id"], quantity="4", reference="R1-R4",
                    part={"name": "Resistor", "code": "R-10K", "category": "electronic",
                          "package": "0603", "value": "10k", "manufacturer": "Sample"})
    send(first)
    pid = first["id"]
    def stock():
        return next(p for p in read("workspace")["parts"] if p["id"] == pid)

    assert stock()["metadata"]["package"] == "0603"
    assert stock()["requirements"][0]["reference"] == "R1-R4"
    other_project = command("project", name="Supply")
    send(other_project)
    second = command("addLine", projectID=other_project["id"], partID=pid, quantity="2")
    send(second)
    send({**second, "id": str(uuid4())}, 409)
    edit = command("editLine", lineID=pid, quantity="5", reference="R1–R5", baseRevision=1)
    send({**edit, "partID": "different"}, 409)
    send(edit)
    send({**edit, "id": str(uuid4())}, 409)
    assert stock()["requirements"][0]["revision"] == 2
    extra = command("receive", partID=pid, quantity="2", stockOnly=True)
    send(extra)
    assert stock()["lots"][0]["free"] == 2
    send(command("allocate", lineID=second["id"], baseRevision=1, receiptID=extra["id"], quantity="2"))
    send(command("allocate", lineID=pid, baseRevision=2, receiptID=extra["id"], quantity="1"), 409)
    order = command("order", lineID=pid, baseRevision=2, quantity="5")
    send(order)
    receipt = command("receive", orderID=order["id"], partID=pid, quantity="3")
    send(receipt)
    check = stock()
    assert check["orders"][0]["remaining"] == 2 and check["purchased"] == 5
    assert [r["toBuy"] for r in check["requirements"]] == [0, 0]
    correction = command("reverse", receiptID=receipt["id"], reason="Duplicate delivery")
    send(correction)
    send(correction)
    send({**correction, "id": str(uuid4())}, 409)
    check = stock()
    assert check["orders"][0]["remaining"] == 5 and check["purchased"] == 2
    assert check["requirements"][0]["reserved"] == 0
    send(command("cancel", orderID=order["id"]))
    send(command("allocate", receiptID=receipt["id"], lineID=pid, baseRevision=2, quantity="1"), 404)
    assert stock()["requirements"][0]["toBuy"] == 5
    exported = read("export")
    assert exported["receipt_reversals"][0]["quantity"] == "-3"
    assert any(r["id"] == receipt["id"] for r in exported["receipts"])
    assert any(e["command"] == correction for e in exported["events"])
    changes = read(f"changes?after={baseline['cursor']}")["events"]
    replay = {}
    for table in ("parts", *TABLES):
        state = replay[table] = {r["id"]: r for r in baseline[table]}
        for event in changes:
            state.update({r["id"]: r for r in event["upserts"].get(table, [])})
        assert state == {r["id"]: r for r in exported[table]}, table
    assert totals(replay) == {line["id"]: {k: int(line[k]) for k in ("reserved", "installed", "incoming", "to_buy")}
                              for line in exported["balances"]}
    print("PASS projects, typed catalog, revisions, stock, explicit allocation, receiving, correction and replay")

    # Rename and delete keep every purchase
    rover = command("project", name="Rover")
    send(rover)
    line = command("addLine", projectID=rover["id"], partID="bolt", quantity="6")
    send(line)
    bought = command("receive", partID="bolt", lineID=line["id"], quantity="4")
    send(bought)
    order = command("order", lineID=line["id"], baseRevision=1, quantity="2")
    send(order)
    change = command("propose", lineID=line["id"], baseRevision=1, partID="bolt", quantity="9")
    send(change)
    addition = command("proposeLine", projectID=rover["id"], partID="connector", quantity="1")
    send(addition)
    shown = {p["id"]: p for p in read("workspace")["proposals"]}
    assert (shown[change["id"]]["action"], shown[change["id"]]["current"], shown[change["id"]]["quantity"]) == ("change", 6, 9)
    assert (shown[addition["id"]]["action"], shown[addition["id"]]["code"], shown[addition["id"]]["stale"]) == ("add", "XT60", False)
    agent = request("agents", {"name": "Checker"}, 201, token)["token"]
    renamed = command("renameProject", projectID=rover["id"], name="Rover Mk2")
    request("commands", renamed, 403, agent)
    send({**renamed, "id": str(uuid4()), "name": " supply "}, 409)
    send(renamed)
    send(command("renameProject", projectID=rover["id"], name="rover mk2"))
    names = {p["name"] for p in read("workspace")["projects"]}
    assert "rover mk2" in names and "Rover" not in names
    removal = command("deleteProject", projectID=rover["id"])
    request("commands", removal, 403, agent)
    send(removal)
    send(removal)
    send({**removal, "id": str(uuid4())}, 409)
    after = read("export")
    assert "rover mk2" not in {p["name"] for p in read("workspace")["projects"]}
    assert next(p for p in after["projects"] if p["id"] == rover["id"])["deleted_at"]
    assert next(d for d in after["demand"] if d["id"] == line["id"])["quantity"] == "0"
    assert sum(int(a["quantity"]) for a in after["allocations"] if a["receipt_id"] == bought["id"]) == 0
    assert any(r["id"] == bought["id"] for r in after["receipts"])
    assert next(o for o in after["purchase_orders"] if o["id"] == order["id"])["cancelled"]
    assert all(p["rejected_by"] for p in after["proposals"] if p["id"] in (change["id"], addition["id"]))
    assert not {change["id"], addition["id"]} & {p["id"] for p in read("workspace")["proposals"]}
    bolt = next(p for p in read("workspace")["parts"] if p["id"] == "bolt")
    assert next(lot for lot in bolt["lots"] if lot["id"] == bought["id"])["free"] == 4
    send(command("addLine", projectID=rover["id"], partID="bolt", quantity="1"), 409)
    send(command("editLine", lineID=line["id"], baseRevision=2, quantity="3", reference=""), 409)
    send(command("renameProject", projectID=rover["id"], name="Back"), 409)
    send(command("approve", proposalID=change["id"]), 409)
    send(command("project", name="Rover Mk2"))
    replay = {r["id"]: r for r in baseline["projects"]}
    for event in read(f"changes?after={baseline['cursor']}")["events"]:
        replay.update({r["id"]: r for r in event["upserts"].get("projects", [])})
    assert replay == {r["id"]: r for r in read("export")["projects"]}
    print("PASS rename and delete projects, keeping receipts as free stock, with replay")

    # Expedition: saved shops and an ordered run
    mark = read()
    karakoy = command("saveShop", shopID=str(uuid4()), name="Karaköy Rulman", address="Kemankeş Cd. 12, İstanbul",
                      latitude=41.0236, longitude=28.9772, note="Closes at 18:00")
    perpa = command("saveShop", shopID=str(uuid4()), name=" Perpa ", address="")
    request("commands", karakoy, 403, agent)
    send(karakoy)
    send(karakoy)
    send(perpa)
    send(command("saveShop", shopID=str(uuid4()), name="Half", latitude=41.0), 422)
    send(command("saveShop", shopID=str(uuid4()), name="Far", latitude=91.0, longitude=0.0), 422)
    stops = [{"shopID": karakoy["shopID"], "partIDs": ["bearing"], "visited": False},
             {"shopID": perpa["shopID"], "partIDs": ["connector", "bolt"]}]
    plan = command("planRun", stops=stops)
    request("commands", plan, 403, agent)
    send(plan)
    shown = read("workspace")
    assert [s["name"] for s in shown["shops"]] == ["Karaköy Rulman", "Perpa"]
    assert shown["shops"][0]["latitude"] == 41.0236 and shown["shops"][1]["latitude"] is None
    assert [(s["shopID"], s["partIDs"], s["visited"]) for s in shown["stops"]] == [
        (karakoy["shopID"], ["bearing"], False), (perpa["shopID"], ["connector", "bolt"], False)]
    send(command("planRun", stops=[stops[0], {**stops[1], "partIDs": ["bearing"]}]), 422)
    send(command("planRun", stops=[stops[0], stops[0]]), 422)
    send(command("planRun", stops=[{"shopID": str(uuid4())}]), 409)
    send(command("planRun", stops=[{"shopID": perpa["shopID"], "partIDs": ["nope"]}]), 404)
    # Reordered and one visited: the whole run is replaced.
    send(command("planRun", stops=[{**stops[1], "visited": True}, stops[0]]))
    assert [s["visited"] for s in read("workspace")["stops"]] == [True, False]
    send(command("saveShop", shopID=perpa["shopID"], name="Perpa Ticaret Merkezi", address="Okmeydanı"))
    gone = command("deleteShop", shopID=perpa["shopID"])
    send(gone)
    send(gone)
    shown = read("workspace")
    assert [s["name"] for s in shown["shops"]] == ["Karaköy Rulman"]
    assert [s["shopID"] for s in shown["stops"]] == [karakoy["shopID"]]
    send(command("saveShop", shopID=perpa["shopID"], name="Back"), 409)
    send(command("deleteShop", shopID=str(uuid4())), 404)
    other_view = request("workspace", token=account())
    assert other_view["shops"] == [] and other_view["stops"] == []
    exported = read("export")
    for table in ("shops", "runs"):
        replay = {r["id"]: r for r in mark[table]}
        for event in read(f"changes?after={mark['cursor']}")["events"]:
            replay.update({r["id"]: r for r in event["upserts"].get(table, [])})
        assert replay == {r["id"]: r for r in exported[table]}, table
    print("PASS saved shops, ordered run, visited stops, deleted shop leaves the run, with replay")

    # Use stock: free lots, oldest first, for the lines still to buy
    stocker = account()

    def stock_send(cmd, status=200):
        return request("commands", cmd, status, stocker)

    def bearing_now():
        return next(p for p in request("workspace", token=stocker)["parts"] if p["id"] == "bearing")

    start = request("snapshot", token=stocker)
    lines = {r["project"]: r["lineID"] for r in bearing_now()["requirements"]}
    stock_send(command("receive", partID="bearing", quantity="2", stockOnly=True))
    stock_send(command("receive", partID="bearing", quantity="3", stockOnly=True))
    older, newer = sorted(bearing_now()["lots"], key=lambda lot: lot["received"])
    assert (older["quantity"], newer["quantity"]) == (2, 3)
    assert {r["project"]: r["toBuy"] for r in bearing_now()["requirements"]} == {"CNC Prototype": 1, "Robot V2": 3}
    request("commands", command("useStock", partID="bearing"), 403, agent)
    scoped = command("useStock", partID="bearing", lineIDs=[lines["CNC Prototype"]])
    stock_send(scoped)
    stock_send(scoped)
    shown = bearing_now()
    assert {r["project"]: (r["toBuy"], r["reserved"]) for r in shown["requirements"]} == {
        "CNC Prototype": (0, 1), "Robot V2": (3, 0)}
    stock_send(command("useStock", partID="bearing"))
    shown = bearing_now()
    assert {r["project"]: r["toBuy"] for r in shown["requirements"]} == {"CNC Prototype": 0, "Robot V2": 0}
    assert {lot["id"]: lot["free"] for lot in shown["lots"]} == {older["id"]: 0, newer["id"]: 1}
    cursor = request("snapshot", token=stocker)["cursor"]
    stock_send(command("useStock", partID="bearing"))
    assert request("changes?after=%d" % cursor, token=stocker)["events"][0]["upserts"] == {}
    stock_send(command("useStock", partID="nope"), 404)
    stock_send(command("useStock", partID="bearing", lineIDs=[lines["Robot V2"]] * 2), 422)
    exported = request("export", token=stocker)
    replay = {r["id"]: r for r in start["allocations"]}
    for event in request(f"changes?after={start['cursor']}", token=stocker)["events"]:
        replay.update({r["id"]: r for r in event["upserts"].get("allocations", [])})
    assert replay == {r["id"]: r for r in exported["allocations"]}
    print("PASS use stock: scoped, oldest lot first, no-op when nothing is short, with replay")

    # Stock first: a new line can reserve free stock, and approval always does.
    spare = account()
    spare_agent = request("agents", {"name": "Stock"}, 201, spare)["token"]

    def spare_part(pid):
        return next(p for p in request("workspace", token=spare)["parts"] if p["id"] == pid)

    request("commands", command("receive", partID="connector", quantity="10", stockOnly=True), 200, spare)
    request("commands", command("receive", partID="bolt", quantity="3", stockOnly=True), 200, spare)
    bench = command("project", name="Bench")
    request("commands", bench, 200, spare)
    reserved = command("addLine", projectID=bench["id"], partID="connector", quantity="6", useStock=True)
    request("commands", reserved, 200, spare)
    line = next(r for r in spare_part("connector")["requirements"] if r["lineID"] == reserved["id"])
    assert (line["reserved"], line["toBuy"]) == (6, 0)
    # The CNC line was not touched: useStock is scoped to the new line.
    assert next(r for r in spare_part("connector")["requirements"] if r["project"] == "CNC Prototype")["reserved"] == 0
    plain = command("addLine", projectID=bench["id"], partID="bearing", quantity="1")
    request("commands", plain, 200, spare)
    request("commands", command("proposeLine", projectID=bench["id"], partID="bolt", quantity="5",
                                useStock=True), 422, spare_agent)
    proposal = command("proposeLine", projectID=bench["id"], partID="bolt", quantity="5")
    request("commands", proposal, 200, spare_agent)
    shown = next(p for p in request("workspace", token=spare)["proposals"] if p["id"] == proposal["id"])
    assert shown["free"] == 3
    request("commands", command("approve", proposalID=proposal["id"]), 200, spare)
    line = next(r for r in spare_part("bolt")["requirements"] if r["project"] == "Bench")
    assert (line["reserved"], line["toBuy"]) == (3, 2)
    print("PASS stock first: new lines and approved proposals reserve free stock, agents can't")

    # Borrow: reserved stock moves between projects, and the lender goes back to buying.
    lender = account()

    def lend(cmd, status=200):
        return request("commands", cmd, status, lender)

    def lines_now(pid):
        part = next(p for p in request("workspace", token=lender)["parts"] if p["id"] == pid)
        return {r["project"]: r for r in part["requirements"]}

    start = request("snapshot", token=lender)
    lend(command("receive", partID="bearing", quantity="4"))
    assert {k: (v["reserved"], v["toBuy"]) for k, v in lines_now("bearing").items()} == {
        "CNC Prototype": (1, 0), "Robot V2": (3, 0)}
    rig = command("project", name="Rig")
    lend(rig)
    rig_line = command("addLine", projectID=rig["id"], partID="bearing", quantity="2")
    lend(rig_line)
    robot = lines_now("bearing")["Robot V2"]["lineID"]
    moved = command("borrow", lineID=rig_line["id"], fromLineID=robot, quantity="2")
    lend(moved)
    lend(moved)
    assert {k: (v["reserved"], v["toBuy"]) for k, v in lines_now("bearing").items()} == {
        "CNC Prototype": (1, 0), "Rig": (2, 0), "Robot V2": (1, 2)}
    # Nothing left to need: a late borrow moves nothing.
    cursor = request("snapshot", token=lender)["cursor"]
    lend(command("borrow", lineID=rig_line["id"], fromLineID=robot, quantity="5"))
    assert request(f"changes?after={cursor}", token=lender)["events"][0]["upserts"] == {}
    lend(command("borrow", lineID=robot, fromLineID=robot, quantity="1"), 422)
    bolt_line = lines_now("bolt")["Robot V2"]["lineID"]
    lend(command("borrow", lineID=bolt_line, fromLineID=rig_line["id"], quantity="1"), 409)
    lend(command("borrow", lineID=str(uuid4()), fromLineID=robot, quantity="1"), 404)
    request("commands", command("borrow", lineID=rig_line["id"], fromLineID=robot, quantity="1"), 404, token)
    exported = request("export", token=lender)
    replay = {r["id"]: r for r in start["allocations"]}
    for event in request(f"changes?after={start['cursor']}", token=lender)["events"]:
        replay.update({r["id"]: r for r in event["upserts"].get("allocations", [])})
    assert replay == {r["id"]: r for r in exported["allocations"]}
    print("PASS borrow: moves reservations between projects, clamps, refuses mismatches, with replay")

    # Installed: pieces in the build are used up. They stay the line's and leave what is on hand.
    main.windows.clear()  # This suite needs more accounts than one address may create.
    fitter = account()
    fitter_agent = request("agents", {"name": "Fitter"}, 201, fitter)["token"]

    def fit(cmd, status=200, who=None):
        return request("commands", cmd, status, who or fitter)

    def seen():
        """Per project (reserved, installed, to buy), and what is on hand."""
        part = next(p for p in request("workspace", token=fitter)["parts"] if p["id"] == "bearing")
        return ({r["project"]: (r["reserved"], r["installed"], r["toBuy"]) for r in part["requirements"]},
                part["purchased"] - part["installed"])

    def fit_line(line_id):
        return next(d for d in request("snapshot", token=fitter)["demand"] if d["id"] == line_id)

    start = request("snapshot", token=fitter)
    part = next(p for p in request("workspace", token=fitter)["parts"] if p["id"] == "bearing")
    robot, cnc = ({r["project"]: r["lineID"] for r in part["requirements"]}[n] for n in ("Robot V2", "CNC Prototype"))
    first, second = (command("receive", partID="bearing", lineID=robot, quantity=n) for n in ("2", "1"))
    fit(first)
    fit(second)
    assert seen() == ({"CNC Prototype": (0, 0, 1), "Robot V2": (3, 0, 0)}, 3)
    build = command("install", lineID=robot, quantity="2")
    request("commands", build, 403, fitter_agent)
    request("commands", command("uninstall", lineID=robot, quantity="1"), 403, fitter_agent)
    request("commands", {**build, "id": str(uuid4())}, 404, token)
    fit(build)
    fit(build)
    assert seen() == ({"CNC Prototype": (0, 0, 1), "Robot V2": (1, 2, 0)}, 1)
    # More than is reserved installs what is there, and nothing at all changes nothing.
    fit(command("install", lineID=robot, quantity="9"))
    fit(command("install", lineID=cnc, quantity="1"))
    assert seen() == ({"CNC Prototype": (0, 0, 1), "Robot V2": (0, 3, 0)}, 0)
    # An installed piece can't be lent, and its receipt can't be reversed.
    fit(command("borrow", lineID=cnc, fromLineID=robot, quantity="1"))
    assert seen()[0]["CNC Prototype"] == (0, 0, 1)
    assert fit(command("reverse", receiptID=first["id"], reason="Wrong"), 409)["detail"] == "stock_installed"
    fit(command("uninstall", lineID=robot, quantity="1"))
    assert seen() == ({"CNC Prototype": (0, 0, 1), "Robot V2": (1, 2, 0)}, 1)
    # A smaller line frees what is only reserved. Installed pieces stay used up, even past what it needs.
    fit(command("editLine", lineID=robot, baseRevision=1, quantity="1", reference=""))
    assert seen() == ({"CNC Prototype": (0, 0, 1), "Robot V2": (0, 2, 0)}, 1)
    fit(command("useStock", partID="bearing"))
    assert seen() == ({"CNC Prototype": (1, 0, 0), "Robot V2": (0, 2, 0)}, 1)
    fit(command("editLine", lineID=robot, baseRevision=2, quantity="4", reference=""))
    assert seen()[0]["Robot V2"] == (0, 2, 2)
    order = command("order", lineID=robot, baseRevision=3, quantity="2")
    fit(order)
    assert seen()[0]["Robot V2"] == (0, 2, 0)
    fit(command("cancel", orderID=order["id"]))
    # Swapped for another part: the old pieces stay used up and don't count toward the new part.
    line = fit_line(robot)
    swap = command("propose", lineID=robot, baseRevision=line["revision"], partID="bolt", quantity="4",
                   agentRef="agent-1", source=source)
    fit(swap)
    fit(command("approve", proposalID=swap["id"]))
    fit(command("uninstall", lineID=robot, quantity="2"))
    balance = next(b for b in request("snapshot", token=fitter)["balances"] if b["id"] == robot)
    assert (balance["reserved"], balance["installed"], balance["to_buy"]) == ("0", "0", "4")
    assert seen() == ({"CNC Prototype": (1, 0, 0)}, 1)
    # A deleted project keeps them too. Only what was still on the shelf comes back.
    fit(command("install", lineID=cnc, quantity="1"))
    fit(command("receive", partID="bolt", lineID=robot, quantity="4"))
    fit(command("install", lineID=robot, quantity="3"))
    project = next(p for p in request("snapshot", token=fitter)["projects"] if p["name"] == "Robot V2")
    fit(command("deleteProject", projectID=project["id"]))
    bolt = next(p for p in request("workspace", token=fitter)["parts"] if p["id"] == "bolt")
    assert bolt["purchased"] - bolt["installed"] == 1 and sum(lot["free"] for lot in bolt["lots"]) == 1
    fit(command("uninstall", lineID=robot, quantity="1"), 409)
    assert seen() == ({"CNC Prototype": (0, 1, 0)}, 0)
    exported = request("export", token=fitter)
    replay = {t: {r["id"]: r for r in start[t]} for t in TABLES}
    for event in request(f"changes?after={start['cursor']}", token=fitter)["events"]:
        for table in TABLES:
            replay[table].update({r["id"]: r for r in event["upserts"].get(table, [])})
    assert replay == {t: {r["id"]: r for r in exported[t]} for t in TABLES}
    assert totals(replay) == {line["id"]: {k: int(line[k]) for k in ("reserved", "installed", "incoming", "to_buy")}
                              for line in exported["balances"]}
    print("PASS installed parts: used up, put back, kept through edits, swaps and deletion, with replay")

    # Build plans: the agent writes plates, print specs and steps; the engineer ticks steps.
    maker = account()
    maker_agent = request("agents", {"name": "Builder"}, 201, maker)["token"]

    def make(cmd, status=200, who=None):
        return request("commands", cmd, status, who or maker)

    def build_now(project_id):
        return next((b for b in request("workspace", token=maker)["builds"] if b["projectID"] == project_id), None)

    start = request("snapshot", token=maker)
    mini = command("project", name="Mini")
    make(mini)
    tyre = command("proposeLine", projectID=mini["id"], quantity="4", reference="Tyres plate",
                   part={"name": "Tyre", "code": "Tyre", "category": "printed", "material": "TPU 95A"})
    make(tyre, who=maker_agent)
    plan = {"notes": "A1 mini, 0.6 mm, textured PEI.", "plates": [
        {"id": "Tyres", "name": "Tyres", "material": "TPU 95A", "nozzle": "0.6", "printer": "A1 mini",
         "settings": {"walls": "2", "infill": "0%"}, "grams": 23.55, "minutes": 109.9,
         "items": [{"partID": tyre["id"], "quantity": 4}]},
        {"id": "TrialTyre", "name": "Trial tyre", "material": "TPU 95A", "trial": True,
         "items": [{"partID": tyre["id"], "quantity": 1}]}],
        "parts": [{"partID": tyre["id"], "notes": "Check all 18 windows are open.", "mesh": "Tyre"}],
        "steps": [{"id": "wheels", "phase": "Wheels", "title": "Fit the tyres", "parts": [tyre["id"], "bearing"],
                   "view": "exploded"}]}
    first = command("setBuildPlan", projectID=mini["id"], baseRevision=0, plan=plan, agentRef="thread-1")
    make(first, who=maker_agent)
    make(first, who=maker_agent)
    shown = build_now(mini["id"])
    assert (shown["revision"], shown["author"], shown["progress"]) == (1, "Builder", {})
    assert shown["plan"]["plates"][0]["settings"] == {"walls": "2", "infill": "0%"}
    assert shown["plan"]["steps"][0]["view"] == "exploded" and shown["plan"]["plates"][1]["trial"]
    # Stale, unknown parts, duplicates and bad values are refused.
    make(command("setBuildPlan", projectID=mini["id"], baseRevision=0, plan=plan), 409, maker_agent)
    bad_part = {**plan, "steps": [{"id": "x", "phase": "P", "title": "T", "parts": ["ghost"]}]}
    assert make(command("setBuildPlan", projectID=mini["id"], baseRevision=1, plan=bad_part), 422)["detail"] == {
        "code": "unknown_part", "parts": ["ghost"]}
    twice = {**plan, "steps": plan["steps"] * 2}
    make(command("setBuildPlan", projectID=mini["id"], baseRevision=1, plan=twice), 422)
    wide = {**plan, "plates": [{**plan["plates"][0], "nozzle": "6"}]}
    make(command("setBuildPlan", projectID=mini["id"], baseRevision=1, plan=wide), 422)
    request("commands", command("setBuildPlan", projectID=mini["id"], baseRevision=1, plan=plan), 404, token)
    # Progress is the engineer's, and survives a plan revision that drops and restores the step.
    make(command("markStep", projectID=mini["id"], step="wheels", done=True), 403, maker_agent)
    tick = command("markStep", projectID=mini["id"], step="wheels", done=True)
    make(tick)
    make(tick)
    make(command("markStep", projectID=mini["id"], step="wheels", note=" Front pair snug "))
    assert build_now(mini["id"])["progress"] == {"wheels": {"done": True, "note": "Front pair snug"}}
    make(command("setBuildPlan", projectID=mini["id"], baseRevision=1, plan={**plan, "steps": []}), who=maker_agent)
    make(command("markStep", projectID=mini["id"], step="wheels", done=False))
    make(command("setBuildPlan", projectID=mini["id"], baseRevision=2, plan=plan), who=maker_agent)
    assert build_now(mini["id"])["progress"] == {"wheels": {"done": False, "note": "Front pair snug"}}
    # Approval gives the new part its proposal's ID, so the plan's references hold.
    make(command("approve", proposalID=tyre["id"]))
    printed = next(p for p in request("workspace", token=maker)["parts"] if p["id"] == tyre["id"])
    assert printed["metadata"]["category"] == "printed" and printed["requirements"][0]["toBuy"] == 4
    # Printing is an order on the line, a printed copy a receipt.
    make(command("order", lineID=tyre["id"], baseRevision=1, quantity="4"))
    make(command("receive", partID=tyre["id"], quantity="1", orderID=next(
        p for p in request("workspace", token=maker)["parts"] if p["id"] == tyre["id"])["orders"][0]["id"]))
    line = next(p for p in request("workspace", token=maker)["parts"] if p["id"] == tyre["id"])["requirements"][0]
    assert (line["reserved"], line["incoming"], line["toBuy"]) == (1, 3, 0)
    exported = request("export", token=maker)
    replay = {}
    for event in request(f"changes?after={start['cursor']}", token=maker)["events"]:
        for table in ("build_plans", "build_progress"):
            replay.update({(table, r["id"]): r for r in event["upserts"].get(table, [])})
    assert replay == {(t, r["id"]): r for t in ("build_plans", "build_progress") for r in exported[t]}
    make(command("deleteProject", projectID=mini["id"]))
    assert build_now(mini["id"]) is None
    make(command("markStep", projectID=mini["id"], step="wheels", done=True), 409)
    print("PASS build plans: agent writes, revision checks, part references, engineer progress, printing, replay")

    # Two projects propose the same new parts before either is approved.
    def proposed(where, code, name, quantity="2", **details):
        cmd = command("proposeLine", projectID=where["id"], quantity=quantity, part={
            "name": name, "code": code, "category": "mechanical", **details})
        make(cmd, who=maker_agent)
        return cmd

    left, right = command("project", name="Left"), command("project", name="Right")
    make(left)
    make(right)
    first = proposed(left, "608ZZ", "Ball bearing")
    second = proposed(right, "608zz", "Bearing 608", dimensions="8 x 22 x 7 mm")
    other = proposed(right, "608ZZ-SKF", "Bearing")
    body, same_body, other_body = (proposed(where, "Body", name, category="printed", material="PETG")
                                   for where, name in ((left, "Body"), (right, "Body"), (right, "Dog body")))
    maker_x, maker_y = proposed(left, "RC", "Resistor", manufacturer="X"), proposed(right, "RC", "Resistor", manufacturer="Y")
    plan = {"plates": [{"id": "A", "name": "A", "material": "PETG", "items": [{"partID": same_body["id"], "quantity": 2}]}],
            "steps": [{"id": "s", "phase": "P", "title": "T", "parts": [second["id"], other["id"]]}]}
    make(command("setBuildPlan", projectID=right["id"], baseRevision=0, plan=plan), who=maker_agent)
    before = request("export", token=maker)
    make(command("receive", partID="bolt", quantity="1", stockOnly=True))
    for cmd in (first, body, maker_x):
        make(command("approve", proposalID=cmd["id"]))
    shown = {p["id"]: p for p in request("workspace", token=maker)["proposals"]}
    assert not shown[second["id"]]["stale"] and shown[second["id"]]["name"] == "Ball bearing"
    build = next(b for b in request("workspace", token=maker)["builds"] if b["projectID"] == right["id"])
    assert build["revision"] == 3 and build["plan"]["steps"][0]["parts"] == [first["id"], other["id"]]
    assert build["plan"]["plates"][0]["items"][0]["partID"] == body["id"]
    for cmd in (second, same_body, other_body, other, maker_y):
        make(command("approve", proposalID=cmd["id"]))
    exported = request("export", token=maker)
    codes = [p["code"].casefold() for p in exported["parts"] if p["id"] not in {q["id"] for q in before["parts"]}]
    # The other body has another name, and the other resistor another maker.
    assert sorted(codes) == ["608zz", "608zz-skf", "body", "body", "rc", "rc"], codes
    assert {d["project_id"] for d in exported["demand"] if d["part_id"] == first["id"]} == {left["id"], right["id"]}
    # A proposal planned before the approval joins the catalog part too, and can't ask for it twice.
    late = command("project", name="Late")
    make(late)
    joined = proposed(late, "608ZZ", "Ball bearing")
    assert next(p for p in request("export", token=maker)["proposals"] if p["id"] == joined["id"])["part_id"] == first["id"]
    make(command("proposeLine", projectID=left["id"], quantity="1", part={
        "name": "Ball bearing", "code": "608ZZ", "category": "mechanical"}), 409, maker_agent)
    replay = {(t, r["id"]): r for t in ("parts", "proposals", "build_plans") for r in before[t]}
    for event in request(f"changes?after={before['cursor']}", token=maker)["events"]:
        for table in ("parts", "proposals", "build_plans"):
            replay.update({(table, r["id"]): r for r in event["upserts"].get(table, [])})
    exported = request("export", token=maker)
    assert replay == {(t, r["id"]): r for t in ("parts", "proposals", "build_plans") for r in exported[t]}
    print("PASS shared new parts: one catalog part across projects, build plans follow, different parts stay apart")

    # Tags, prices and what was paid.
    buyer = account()
    buyer_agent = request("agents", {"name": "Pricer"}, 201, buyer)["token"]

    def pay(cmd, status=200, who=None):
        return request("commands", cmd, status, who or buyer)

    def part_now(pid="bearing"):
        return next(p for p in request("workspace", token=buyer)["parts"] if p["id"] == pid)

    start = request("snapshot", token=buyer)
    assert (part_now()["tags"], part_now()["price"]) == ([], None)
    pay(command("tagPart", partID="bearing", add=["Wheel", " wheel "]))
    pay(command("tagPart", partID="bearing", add=["rotary", "WHEEL"]), who=buyer_agent)
    assert part_now()["tags"] == [{"name": "Wheel", "by": None}, {"name": "rotary", "by": "Pricer"}]
    # Another part takes the spelling already in use.
    pay(command("tagPart", partID="bolt", add=["wheel"]), who=buyer_agent)
    assert part_now("bolt")["tags"] == [{"name": "Wheel", "by": "Pricer"}]
    assert pay(command("tagPart", partID="bearing", remove=["wheel"]), 409, buyer_agent)["detail"] == "engineer_tag"
    pay(command("tagPart", partID="bearing", remove=["Rotary", "never there"]), who=buyer_agent)
    pay(command("tagPart", partID="bearing", add=["a, b"]), 422)
    pay(command("tagPart", partID="bearing", add=[f"t{n}" for n in range(20)]), 422)
    pay(command("tagPart", partID="bearing", remove=["wheel"]))
    assert part_now()["tags"] == []

    quote = {"amount": "12.5", "currency": "TRY", "url": "https://shop.example.org/608?variant=2"}
    pay(command("setPrice", partID="bearing", price=quote), who=buyer_agent)
    price = part_now()["price"]
    assert {k: price[k] for k in quote} == quote and price["by"] == "Pricer" and price["at"]
    for bad in ({"amount": "12,5"}, {"amount": "-1"}, {"amount": "1e3"}, {"currency": "try"}, {"url": "http://shop.example.org/"},
                {"url": "https://me:secret@shop.example.org/"}, {"url": "javascript:alert(1)"}):
        pay(command("setPrice", partID="bearing", price={**quote, **bad}), 422)
    pay(command("setPrice", partID="bearing"), 403, buyer_agent)
    pay(command("setPrice", partID="bearing"))
    assert part_now()["price"] is None

    # Four bought for 50, three of them for one project: each line carries its share.
    robot, cnc = ({r["project"]: r["lineID"] for r in part_now()["requirements"]}[n] for n in ("Robot V2", "CNC Prototype"))
    bought = {"id": str(uuid4()), "partID": "bearing", "quantity": 4, "paid": "50", "currency": "TRY"}
    request("purchases", {**bought, "currency": None}, 422, buyer)
    request("purchases", bought, 200, buyer)
    request("purchases", bought, 200, buyer)
    request("purchases", {**bought, "paid": "60"}, 409, buyer)
    spent = {r["project"]: r["spent"] for r in part_now()["requirements"]}
    assert spent == {"Robot V2": [{"currency": "TRY", "amount": "37.5", "pieces": 3}],
                     "CNC Prototype": [{"currency": "TRY", "amount": "12.5", "pieces": 1}]}, spent
    assert [(x["paid"], x["currency"]) for x in part_now()["lots"]] == [("50", "TRY")]
    pay(command("setPaid", receiptID=bought["id"], paid="4.99", currency="EUR"), 403, buyer_agent)
    pay(command("setPaid", receiptID=bought["id"], paid="4.99"), 422)
    pay(command("setPaid", receiptID=bought["id"], paid="4.99", currency="EUR"))
    assert part_now()["requirements"][0]["spent"] == [{"currency": "EUR", "amount": "1.2475", "pieces": 1}]
    # Installed pieces were paid for too. Without a payment there is nothing to say.
    pay(command("install", lineID=robot, quantity="3"))
    assert {r["project"]: r["spent"][0]["pieces"] for r in part_now()["requirements"]} == {"CNC Prototype": 1, "Robot V2": 3}
    pay(command("setPaid", receiptID=bought["id"]))
    assert part_now()["requirements"][0]["spent"] is None and part_now()["lots"][0]["paid"] is None

    # A part no project asked for goes on the shelf. The same part again adds to it.
    hub = {"name": "Spare hub", "code": "Mini-Hub", "category": "printed", "material": "PETG", "tags": ["wheel"],
           "price": {"amount": "0.8", "currency": "EUR"}}
    shelf = command("addStock", part=hub, quantity="2", paid="1.6", currency="EUR")
    pay(shelf, 403, buyer_agent)
    pay(shelf)
    pay(shelf)
    pay(command("addStock", part={k: hub[k] for k in ("name", "code", "category")}, quantity="1"))
    made = part_now(shelf["id"])
    assert (made["purchased"], made["requirements"], sum(x["free"] for x in made["lots"])) == (3, [], 3)
    assert made["metadata"] == {"category": "printed", "material": "PETG"} and made["price"]["amount"] == "0.8"
    assert made["tags"] == [{"name": "Wheel", "by": None}] and not made["needsReview"]

    # A proposed new part brings its price and tags, still the agent's after approval.
    project = next(p["id"] for p in request("workspace", token=buyer)["projects"] if p["name"] == "Robot V2")
    motor = {"name": "Motor", "code": "N20-100", "category": "electronic", "tags": ["wheel", "Motor"], "price": quote}
    idea = command("proposeLine", projectID=project, quantity="4", part=motor)
    pay(idea, who=buyer_agent)
    pay(command("approve", proposalID=idea["id"]))
    made = part_now(idea["id"])
    assert made["metadata"] == {"category": "electronic"} and made["price"]["by"] == "Pricer"
    assert made["tags"] == [{"name": "Wheel", "by": "Pricer"}, {"name": "Motor", "by": "Pricer"}]
    # Proposed again for another project, it is that same part, whatever it costs now.
    other_project = next(p["id"] for p in request("workspace", token=buyer)["projects"] if p["name"] == "CNC Prototype")
    again = command("proposeLine", projectID=other_project, quantity="1", part={**motor, "price": {**quote, "amount": "14"}})
    assert pay(again, who=buyer_agent)["upserts"]["proposals"][0]["part_id"] == idea["id"]

    exported = request("export", token=buyer)
    replay = {(t, r["id"]): r for t in ("parts", "receipts", "proposals") for r in start[t]}
    for event in request(f"changes?after={start['cursor']}", token=buyer)["events"]:
        for table in ("parts", "receipts", "proposals"):
            replay.update({(table, r["id"]): r for r in event["upserts"].get(table, [])})
    assert replay == {(t, r["id"]): r for t in ("parts", "receipts", "proposals") for r in exported[t]}
    print("PASS tags, estimates, payments split by line, shelf stock without a project, with replay")


@contextmanager
def serve():
    if not __debug__:
        raise SystemExit("Run without -O to enable assertions")
    old = seed_legacy()
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        server = uvicorn.Server(uvicorn.Config(main.app, log_level="warning"))
        worker = threading.Thread(target=server.run, kwargs={"sockets": [sock]}, daemon=True)
        worker.start()
        try:
            for _ in range(100):
                if server.started:
                    break
                time.sleep(.1)
            assert server.started
            yield f"http://127.0.0.1:{sock.getsockname()[1]}", old
        finally:
            server.should_exit = True
            worker.join(5)


if __name__ == "__main__":
    with serve() as (origin, old):
        check_empty(origin)
        check_limits(origin)
        run(origin, *old)
