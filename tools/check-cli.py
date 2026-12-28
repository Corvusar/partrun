#!/usr/bin/env python3
"""Drive the installed partrun command, its MCP server and the permission rules against a real API.

Needs DATABASE_URL to name an empty partrun_test_* database, and `pip install -e 'cli[mcp]'`.
"""
import asyncio
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import gzip
import hashlib
from http.client import HTTPConnection
import json
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import Request, urlopen
from uuid import uuid4

from mcp.client.session import ClientSession
from mcp.client.stdio import StdioServerParameters, stdio_client

root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("ledger_checks", root / "tools/check-ledger.py")
ledger_checks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ledger_checks)
PARTRUN = [sys.executable, "-m", "partrun"]


def run(origin, home):
    env = {k: v for k, v in os.environ.items() if not k.startswith("PARTRUN_")}
    env |= {"HOME": str(home), "XDG_CONFIG_HOME": str(home / "config"), "COLUMNS": "200"}

    def http(method, path, body=None, token=None, status=200):
        request = Request(f"{origin}/v1/{path}", method=method, data=None if body is None else json.dumps(body).encode(),
                          headers={"Content-Type": "application/json", "Authorization": f"Bearer {token or ''}",
                                   "X-PartRun-Device": str(uuid4())})
        try:
            response = urlopen(request, timeout=10)
        except HTTPError as error:
            response = error
        with response:
            data = response.read()
            assert response.status == status, (method, path, response.status, status, data)
            return json.loads(data) if data else None

    def cli(*args, code=0, stdin=None):
        result = subprocess.run([*PARTRUN, *args], env=env, text=True, input=stdin, capture_output=True, timeout=60)
        assert result.returncode == code, (args, result.returncode, result.stdout, result.stderr)
        return result.stdout if code == 0 else result.stderr

    def read(*args):
        return json.loads(cli(*args, "--json"))

    def terminal(*args, answers, code=0):
        """Run in a terminal, answering each prompt once it appears."""
        pid, fd = pty.fork()
        if pid == 0:
            os.execvpe(PARTRUN[0], [*PARTRUN, *args], env)
        output, waiting = "", list(answers)
        while select.select([fd], [], [], 30)[0]:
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

    account, stranger = http("POST", "accounts", status=201), http("POST", "accounts", status=201)
    key, engineer = account["recoveryKey"], account["token"]
    prompt = "Recovery key"

    assert "partrun login" in cli("projects", code=3)
    assert "terminal" in cli("login", "--server", origin, code=1)
    terminal("login", "--server", origin, answers=[(prompt, stranger["recoveryKey"][:-4] + "AAAA")], code=1)
    assert not list(home.rglob("credentials.json"))
    shown = terminal("login", "--server", origin, "--name", "Test agent", answers=[(prompt, key)])
    assert key not in shown
    saved = next(home.rglob("credentials.json"))
    assert saved.stat().st_mode & 0o777 == 0o600 and "prk1" not in saved.read_text()
    agent = json.loads(saved.read_text())["token"]
    assert read("status")["role"] == "agent"
    # Login ended its own engineer session: only the app's remains.
    with ledger_checks.main.database() as db:
        count = db.execute("SELECT count(*) AS n FROM sessions WHERE account_id=%s", (account["accountID"],)).fetchone()["n"]
    assert count == 1
    print("PASS login keeps the recovery key off disk")

    # Every command type, sent with the agent's token.
    snapshot = http("GET", "snapshot", token=agent)
    line = next(d for d in snapshot["demand"] if d["part_id"] == "bearing" and d["quantity"] == "3")
    project = line["project_id"]
    some = str(uuid4())
    at = {"lineID": line["id"], "baseRevision": 1}
    engineer_only = [
        {"type": "approve", "proposalID": some}, {"type": "reject", "proposalID": some},
        {"type": "order", **at, "quantity": "1"}, {"type": "cancel", "orderID": some},
        {"type": "receive", "partID": "bearing", "quantity": "1"},
        {"type": "allocate", "receiptID": some, **at, "quantity": "1"},
        {"type": "addLine", "projectID": project, "partID": "connector", "quantity": "1"},
        {"type": "editLine", **at, "quantity": "9", "reference": ""},
        {"type": "reverse", "receiptID": some, "reason": "x"},
        {"type": "renameProject", "projectID": project, "name": "Taken"},
        {"type": "deleteProject", "projectID": project},
        {"type": "saveShop", "shopID": some, "name": "Shop"},
        {"type": "deleteShop", "shopID": some},
        {"type": "planRun", "stops": []},
        {"type": "useStock", "partID": "bearing"},
        {"type": "borrow", "lineID": some, "fromLineID": project, "quantity": "1"},
        {"type": "markStep", "projectID": project, "step": "x", "done": True},
        {"type": "install", "lineID": line["id"], "quantity": "1"},
        {"type": "uninstall", "lineID": line["id"], "quantity": "1"},
        {"type": "addStock", "part": {"name": "x", "code": "x", "category": "printed"}, "quantity": "1"},
        {"type": "setPaid", "receiptID": some, "paid": "1", "currency": "EUR"},
    ]
    allowed = {"project", "propose", "proposeLine", "setBuildPlan", "setPrice", "tagPart"}
    kinds = {m.model_fields["type"].annotation.__args__[0] for m in ledger_checks.main.Commands.__origin__.__args__}
    assert {c["type"] for c in engineer_only} | allowed == kinds, "Cover new command types here"
    for command in engineer_only:
        assert http("POST", "commands", {"id": str(uuid4()), **command}, agent, 403)["detail"] == "engineer_required"
    http("POST", "purchases", {"id": str(uuid4()), "partID": "bearing", "quantity": 1}, agent, 403)
    http("POST", "agents", {"name": "another"}, agent, 403)
    http("GET", "agents", token=agent, status=403)
    http("GET", "computers", token=agent, status=403)
    http("POST", "computers/code", token=agent, status=403)
    http("PATCH", f"computers/{some}", {"messages": True}, agent, 403)
    http("DELETE", f"computers/{some}", token=agent, status=403)
    http("DELETE", f"agents/{some}", token=agent, status=403)
    assert http("GET", "snapshot", token=agent) == snapshot
    mine = http("GET", "agents", token=engineer)
    assert [a["name"] for a in mine] == ["Test agent"] and "token" not in mine[0]
    http("DELETE", f"agents/{mine[0]['id']}", token=stranger["token"], status=404)
    assert http("GET", "agents", token=stranger["token"]) == []
    print("PASS agent token can only read, propose and create projects, per command type and account")

    assert [p["project"] for p in read("projects")] == ["CNC Prototype", "Robot V2"]
    assert "partrun projects create" in cli("bom", "Mini", code=1)
    made = json.loads(cli("projects", "create", " Mini ", "--json"))
    assert (made["project"], made["parts"], made["created"]) == ("Mini", 0, True)
    assert "already exists, with 0 parts" in cli("projects", "create", "mini")
    assert json.loads(cli("projects", "create", "MINI", "--json")) == {**made, "created": False}
    assert "name" in cli("projects", "create", "  ", code=1)
    assert [p["project"] for p in read("projects")] == ["CNC Prototype", "Mini", "Robot V2"]
    assert "Mini" in cli("projects")
    # Only the engineer can take it away again.
    assert [(e["command"], e["by"]) for e in read("activity", "--limit", "1")] == [("project", "Test agent")]
    http("POST", "commands", {"type": "deleteProject", "id": str(uuid4()), "projectID": made["project_id"]}, engineer)
    print("PASS an agent creates a project once, and the engineer can delete it")

    bearing = next(r for r in read("missing") if r["code"] == "608-2RS")
    assert bearing["to_buy"] == 4 and bearing["projects"] == {"CNC Prototype": 1, "Robot V2": 3}
    assert "608-2RS" in cli("stock", "sealed") and "3 to change" not in cli("diff", "Robot V2", "--part", "608-2RS", "-q", "3")
    book = home / "bom.csv"
    book.write_text(cli("bom", "Robot V2", "--csv"))
    assert "Nothing to change" in cli("diff", "robot v2", "--file", str(book), "--complete")
    assert "isn't in the catalog" in cli("diff", "Robot V2", "--part", "NOPE", "-q", "1", code=1)
    cli("diff", "Robot V2", code=2)

    book.write_text("code,quantity,reference,name,category,package,value\n"
                    "608-2RS,5,Hub,,,,\nR-10K,12,R1-R12,Resistor,electronic,0603,10k\nXT60,1,J1,,,,\n")
    before = http("GET", "snapshot", token=agent)
    preview = cli("diff", "Robot V2", "--file", str(book))
    assert "~ 608-2RS  3 -> 5" in preview and "+ R-10K  12" in preview and "+ XT60  1" in preview
    assert http("GET", "snapshot", token=agent) == before
    sent = json.loads(cli("propose", "Robot V2", "--file", "-", "--source", "https://example.org/commit/1",
                          "--agent-ref", "thread-7", "--json", stdin=book.read_text()))
    assert all(s["proposal_id"] for s in sent)
    again = json.loads(cli("propose", "Robot V2", "--file", str(book), "--json"))
    assert all(s["already_proposed"] and "proposal_id" not in s for s in again)
    after = http("GET", "snapshot", token=agent)
    assert after["demand"] == before["demand"] and len(after["proposals"]) == 3
    waiting = read("proposals")
    assert {w["by"] for w in waiting} == {"Test agent"} and not any(w["stale"] for w in waiting)
    print("PASS read, CSV round trip, preview, propose, and repeat without duplicates")

    # A person applies. The key must belong to the same account.
    assert "own terminal" in cli("apply", code=1)
    terminal("apply", answers=[("Apply 3?", "n")], code=1)
    terminal("apply", answers=[("Apply 3?", "y"), (prompt, stranger["recoveryKey"])], code=1)
    assert http("GET", "snapshot", token=agent)["demand"] == before["demand"]
    ids = {w["code"]: w["id"] for w in waiting}
    terminal("reject", ids["XT60"][:8], answers=[("Reject 1?", "y"), (prompt, key)])
    # Another device changes the line first, so the proposal is out of date.
    http("POST", "commands", {"type": "editLine", "id": str(uuid4()), **at, "quantity": "4", "reference": ""}, engineer)
    output = terminal("apply", answers=[("Apply 1?", "y"), (prompt, key)])
    assert "OUT OF DATE" in output and "Applied 1 of 1" in output
    http("POST", "commands", {"type": "approve", "id": str(uuid4()), "proposalID": ids["608-2RS"]}, engineer, 409)
    for kind in ("approve", "reject"):
        assert http("POST", "commands", {"type": kind, "id": str(uuid4()), "proposalID": ids["R-10K"]},
                    engineer, 409)["detail"] == "proposal_closed"
    rows = {r["code"]: r for r in read("bom", "Robot V2")}
    assert rows["R-10K"]["to_buy"] == 12 and rows["R-10K"]["package"] == "0603" and rows["R-10K"]["reference"] == "R1-R12"
    assert rows["608-2RS"]["quantity"] == 4 and "XT60" not in rows
    cli("propose", "Robot V2", "--part", "608-2RS", "-q", "5", "--reference", "Hub, sheet 2")
    stale = ids["608-2RS"]
    fresh = next(p["id"] for p in read("proposals") if p["id"] != stale)
    terminal("apply", fresh, answers=[("Apply 1?", "y"), (prompt, key)])
    row = next(r for r in read("bom", "Robot V2") if r["code"] == "608-2RS")
    assert (row["quantity"], row["revision"], row["reference"]) == (5, 3, "Hub, sheet 2")
    terminal("reject", answers=[("Reject 1?", "y"), (prompt, key)])
    assert read("proposals") == []
    print("PASS engineer applies and rejects, with revision checks")

    # Build plans: printed parts go through proposals, the plan names them by part number.
    book.write_text("code,quantity,reference,name,category,material\nMini-Tyre,4,Tyres plate,Tyre,printed,TPU 95A\n")
    cli("propose", "Robot V2", "--file", str(book))
    plan = {"notes": "A1 mini, 0.6 mm", "plates": [
        {"id": "Tyres", "name": "Tyres", "material": "TPU 95A", "nozzle": "0.6", "settings": {"walls": "2"},
         "grams": 23.55, "minutes": 109.9, "items": [{"partID": "Mini-Tyre", "quantity": 5}]}],
        "parts": [{"partID": "mini-tyre", "notes": "Check all 18 windows."}],
        "steps": [{"id": "wheels", "phase": "Wheels", "title": "Fit the tyres", "parts": ["Mini-Tyre", "608-2RS"]}]}
    plan_file = home / "plan.json"
    plan_file.write_text(json.dumps(plan))
    checked = cli("build", "diff", "Robot V2", str(plan_file))
    assert "1 plates, 1 print specs, 1 steps" in checked and "print 5, the BOM needs 4" in checked
    plan_file.write_text(json.dumps({**plan, "steps": [{**plan["steps"][0], "parts": ["NOPE-1"]}]}))
    assert "NOPE-1 isn't in the catalog or in a proposal" in cli("build", "set", "Robot V2", str(plan_file), code=1)
    plan_file.write_text(json.dumps({**plan, "plates": [{**plan["plates"][0], "nozzle": "6"}]}))
    assert "plates.0.nozzle" in cli("build", "set", "Robot V2", str(plan_file), code=1)
    assert "no build plan yet" in cli("build", "show", "Robot V2")
    saved_plan = json.loads(cli("build", "set", "Robot V2", "-", "--agent-ref", "thread-7", "--json", stdin=json.dumps(plan)))
    assert saved_plan["revision"] == 1
    shown = json.loads(cli("build", "show", "Robot V2", "--json"))
    tyre = next(w["id"] for w in read("proposals") if w["code"] == "Mini-Tyre")
    assert shown["author"] == "Test agent" and shown["plan"]["plates"][0]["items"][0]["partID"] == tyre
    assert shown["plan"]["steps"][0]["parts"] == [tyre, "bearing"]
    assert "plate Tyres: TPU 95A, 0.6 mm: 5 x" in cli("build", "show", "Robot V2")
    plan_file.write_text(json.dumps(plan))
    assert "changed this build plan" in cli("build", "set", "Robot V2", str(plan_file), "--base-revision", "0", code=1)
    terminal("apply", answers=[("Apply 1?", "y"), (prompt, key)])
    row = next(r for r in read("bom", "Robot V2") if r["code"] == "Mini-Tyre")
    assert (row["part_id"], row["category"], row["to_buy"]) == (tyre, "printed", 4)
    assert "print 5, the BOM needs 4" in cli("build", "show", "Robot V2")
    print("PASS build plans: printed parts proposed, part numbers resolved, checked, saved and shown")

    # Model bundles: the agent packs and pushes; the phone downloads it gzipped, by its hash.
    top = [(0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 0, 1), (1, 1, 1), (0, 1, 1)]
    stl = home / "paw.stl"
    stl.write_bytes(b"\0" * 80 + struct.pack("<I", 2) + b"".join(
        struct.pack("<3f", 0, 0, 1) + b"".join(struct.pack("<3f", *v) for v in top[i:i + 3]) + b"\0\0" for i in (0, 3)))
    assembly = home / "assembly.json"
    assembly.write_text(json.dumps({"instances": [
        {"mesh": "paw.stl", "name": "Paw FL", "part": "Mini-Tyre", "translate": [40, 30, 0], "explode": [10, 10, 0]},
        {"mesh": "paw.stl", "name": "Paw FR", "part": "Mini-Tyre", "translate": [40, -30, 0], "explode": [10, -10, 0]}]}))
    packed = json.loads(cli("model", "pack", str(assembly), "-o", str(home / "model.prm"), "--json"))
    assert (packed["meshes"], packed["instances"], packed["triangles"]) == (1, 2, 2)
    pushed = json.loads(cli("model", "push", "Robot V2", str(home / "model.prm"), "--json"))
    assert pushed["size"] == packed["bytes"] and pushed["instances"] == 2
    assert "Saved the model: 1 meshes, 2 copies" in cli("model", "push", "Robot V2", str(assembly))
    robot = next(p["id"] for p in http("GET", "snapshot", token=agent)["projects"] if p["name"] == "Robot V2")
    model = next(b for b in http("GET", "workspace", token=engineer)["builds"] if b["projectID"] == robot)["model"]
    assert model == {"sha256": pushed["sha256"], "size": pushed["size"], "meshes": 1, "instances": 2,
                     "author": "Test agent", "stored": True, "kept": False}
    raw = Request(f"{origin}/v1/projects/{robot}/model", headers={"Authorization": f"Bearer {engineer}"})
    with urlopen(raw, timeout=10) as response:
        assert response.headers["Content-Encoding"] == "gzip" and response.headers["ETag"] == f'"{model["sha256"]}"'
        assert hashlib.sha256(gzip.decompress(response.read())).hexdigest() == model["sha256"]
    raw.add_header("If-None-Match", f'"{model["sha256"]}"')
    try:
        urlopen(raw, timeout=10)
        raise AssertionError("expected 304")
    except HTTPError as error:
        assert error.code == 304

    def put(data, token=agent, project=robot):
        request = Request(f"{origin}/v1/projects/{project}/model", data=data, method="PUT",
                          headers={"Authorization": f"Bearer {token}", "Content-Type": "application/octet-stream"})
        try:
            with urlopen(request, timeout=30) as response:
                return response.status, json.load(response)
        except HTTPError as error:
            return error.code, json.loads(error.read() or b"null")
    good = (home / "model.prm").read_bytes()
    assert put(b"STL!" + good[4:])[1]["detail"]["code"] == "invalid_bundle"
    broken = bytearray(good)
    broken[-2:] = b"\xff\xff"  # an index past the last vertex
    assert put(bytes(broken))[0] == 422
    assert put(good, project=str(uuid4()))[0] == 404
    assert put(good, token=stranger["token"])[0] == 404
    # Refused from the declared length, before the body is read.
    address = urlsplit(origin)
    oversized = HTTPConnection(address.hostname, address.port, timeout=10)
    oversized.putrequest("PUT", f"/v1/projects/{robot}/model")
    for name, value in (("Authorization", f"Bearer {agent}"), ("Content-Length", str(16 * 1024 * 1024 + 1))):
        oversized.putheader(name, value)
    oversized.endheaders()
    assert oversized.getresponse().status == 413
    oversized.close()
    (home / "junk.prm").write_bytes(b"not a bundle")
    assert "isn't a PartRun model bundle" in cli("model", "push", "Robot V2", str(home / "junk.prm"), code=1)
    listed = json.loads(cli("model", "export", "Robot V2", "--json"))
    assert listed and all(len(m["size_mm"]) == 3 for m in listed)
    copy = home / "copy.stl"
    cli("model", "export", "Robot V2", listed[0]["mesh"], "-o", str(copy))
    assert len(copy.read_bytes()) == 84 + 50 * listed[0]["triangles"]
    assert "already exists" in cli("model", "export", "Robot V2", listed[0]["mesh"], "-o", str(copy), code=1)
    assert "no mesh named" in cli("model", "export", "Robot V2", "Nope", code=1)
    assert "no 3D model" in cli("model", "export", "CNC Prototype", code=1)
    # A manifest nobody would write by accident is refused, not a server error.
    for hostile in (b"[" * 200_000, b'{"format":1,"instances":[],"meshes":[' + b"[" * 100_000,
                    good[8:8 + struct.unpack_from("<I", good, 4)[0]].rstrip().replace(b'"origin":[', b'"origin":[1' + b"0" * 400 + b",", 1)):
        assert put(b"PRM1" + struct.pack("<I", len(hostile)) + hostile + b"\0" * (-len(hostile) % 4) + good[-200:])[0] == 422
    print("PASS model bundles: pack, push by an agent, gzipped download by hash, validation and limits")

    # Storage: a limit per account. Only a copy the phone also has makes room for a new one.
    import bundles
    snapshot = lambda: http("GET", "storage", token=engineer)
    cnc = next(p["id"] for p in http("GET", "snapshot", token=agent)["projects"] if p["name"] == "CNC Prototype")
    one = snapshot()
    assert one["limit"] == 100_000_000 and [m["project"] for m in one["models"]] == ["Robot V2"]
    assert one["used"] == one["models"][0]["stored"] > 0 and not one["models"][0]["kept"]
    real, bundles.storage_limit = bundles.storage_limit, lambda: one["used"] + 10
    assert put(good, project=cnc)[1]["detail"]["code"] == "storage_full"
    assert "Settings → Storage" in cli("model", "push", "CNC Prototype", str(home / "model.prm"), code=1)
    assert snapshot() == {**one, "limit": one["used"] + 10}  # refused, and nothing was dropped
    assert put(good)[0] == 200  # replacing a model needs no extra room
    sha = snapshot()["models"][0]["sha256"]
    kept = f"projects/{robot}/model/kept"
    http("PUT", kept, {"sha256": sha, "kept": True}, agent, 403)
    http("PUT", kept, {"sha256": sha, "kept": True}, stranger["token"], 404)
    http("PUT", kept, {"sha256": "0" * 64, "kept": True}, engineer, 204)
    assert not snapshot()["models"][0]["kept"]  # that was another version
    http("PUT", kept, {"sha256": sha, "kept": True}, engineer, 204)
    assert "dropped its copy of: Robot V2" in cli("model", "push", "CNC Prototype", str(home / "model.prm"))
    bundles.storage_limit = real
    rows = {m["project"]: m for m in snapshot()["models"]}
    assert rows["Robot V2"]["stored"] == 0 and rows["Robot V2"]["kept"] and rows["CNC Prototype"]["stored"] > 0
    model = next(b for b in http("GET", "workspace", token=engineer)["builds"] if b["projectID"] == robot)["model"]
    assert (model["sha256"], model["stored"], model["kept"]) == (sha, False, True)  # the phone still knows it
    assert http("GET", f"projects/{robot}/model", token=engineer, status=404)["detail"] == "model_not_stored"
    assert "no longer keeps this model" in cli("model", "export", "Robot V2", code=1)
    assert put(good)[1]["freed"] == [] and snapshot()["used"] == 2 * rows["CNC Prototype"]["stored"]
    http("PUT", kept, {"sha256": sha, "kept": False}, engineer, 204)
    assert not any(m["kept"] for m in snapshot()["models"])
    # Two uploads race for the last space, and one is refused.
    http("DELETE", "storage/models", token=engineer, status=204)
    assert snapshot()["used"] == 0
    bundles.storage_limit = lambda: one["used"] + 10
    with ThreadPoolExecutor(2) as pool:
        assert sorted(r[0] for r in pool.map(lambda p: put(good, project=p), (robot, cnc))) == [200, 413]
    bundles.storage_limit = real
    assert put(good)[0] == put(good, project=cnc)[0] == 200
    ledger_checks.main.windows.clear()  # 20 uploads a minute
    # An agent may delete only a copy the phone has too.
    assert http("DELETE", f"projects/{cnc}/model", token=agent, status=409)["detail"] == "last_copy"
    assert "may be the only one" in cli("model", "delete", "CNC Prototype", code=1)
    assert "yes" not in cli("storage") and snapshot()["used"] == 2 * rows["CNC Prototype"]["stored"]
    http("PUT", kept, {"sha256": sha, "kept": True}, engineer, 204)
    seen = json.loads(cli("storage", "--json"))
    assert {m["project"]: m["saved_on_iphone"] for m in seen["models"]} == {"Robot V2": True, "CNC Prototype": False}
    assert seen["free"] == seen["limit"] - seen["used"] > 0
    assert "The iPhone keeps its own" in cli("model", "delete", "Robot V2")
    assert "nothing to delete" in cli("model", "delete", "Robot V2")
    http("DELETE", f"projects/{robot}/model", token=agent, status=204)  # a repeat changes nothing
    left = {m["project"]: m for m in snapshot()["models"]}
    assert left["Robot V2"]["stored"] == 0 and left["Robot V2"]["kept"] and left["CNC Prototype"]["stored"] > 0
    cli("model", "push", "Robot V2", str(home / "model.prm"))  # and back again
    assert next(m for m in snapshot()["models"] if m["project"] == "Robot V2")["stored"] > 0
    http("PUT", kept, {"sha256": sha, "kept": False}, engineer, 204)
    http("DELETE", "storage/models", token=agent, status=403)
    http("DELETE", f"projects/{cnc}/model", token=stranger["token"], status=404)
    http("DELETE", f"projects/{cnc}/model", token=engineer, status=204)
    assert {m["project"]: m["stored"] > 0 for m in snapshot()["models"]} == {"Robot V2": True, "CNC Prototype": False}
    gone = str(uuid4())
    http("POST", "commands", {"type": "project", "id": gone, "name": "Short-lived"}, engineer)
    assert put(good, project=gone)[0] == 200 and len(snapshot()["models"]) == 3
    http("POST", "commands", {"type": "deleteProject", "id": str(uuid4()), "projectID": gone}, engineer)
    assert len(snapshot()["models"]) == 2
    with ledger_checks.main.database() as db:
        assert not db.execute("SELECT 1 FROM model_bundles WHERE id = %s", (gone,)).fetchone()
    print("PASS model storage: limit, room made only from the phone's copies, delete one or all, races and access")

    async def tools():
        parameters = StdioServerParameters(command=PARTRUN[0], args=[*PARTRUN[1:], "mcp"], env=env)
        async with stdio_client(parameters) as (reader, writer), ClientSession(reader, writer) as session:
            await session.initialize()
            names = {t.name for t in (await session.list_tools()).tools}
            assert names == {"list_projects", "create_project", "get_bom", "missing_parts", "search_stock", "list_proposals",
                             "preview_changes", "propose_changes", "get_build_plan", "preview_build_plan",
                             "set_build_plan", "project_cost", "set_prices", "tag_parts",
                             "model_storage", "delete_model"}

            async def call(name, /, **arguments):
                result = await session.call_tool(name, arguments)
                if result.is_error or result.structured_content:
                    return result.is_error, result.structured_content or result.content[0].text
                # A tool returning a plain dict sends it as JSON text.
                return False, json.loads(result.content[0].text)

            error, bom = await call("get_bom", project="CNC Prototype")
            assert not error and {r["code"] for r in bom["result"]} == {"608-2RS", "XT60"}
            change = {"project": "CNC Prototype", "changes": [{"part": "XT60", "quantity": 6}]}
            error, plan = await call("preview_changes", **change)
            assert not error and plan["result"][0]["to_buy_after"] == 6
            assert read("proposals") == []
            error, sent = await call("propose_changes", **change, agent_ref="thread-9")
            assert not error and sent["result"][0]["proposal_id"]
            quote = {"part": "XT60", "amount": "18.90", "currency": "try", "url": "https://shop.example.org/xt60"}
            error, priced = await call("set_prices", prices=[quote])
            assert not error and priced["result"][0]["price"]["currency"] == "TRY"
            error, message = await call("set_prices", prices=[quote, {**quote, "part": "Nope"}])
            assert error and "isn't in the catalog" in message
            error, tagged = await call("tag_parts", part="XT60", add=["power"])
            assert not error and tagged["tags"] == ["power"]
            error, found = await call("search_stock", tag="Power")
            assert not error and [r["code"] for r in found["result"]] == ["XT60"]
            error, cost = await call("project_cost", project="CNC Prototype")
            assert not error and (cost["estimated"], cost["unpriced"]) == ({"TRY": "75.60"}, ["608-2RS"])
            error, room = await call("model_storage")
            assert not error and {m["project"]: m["on_server"] > 0 for m in room["models"]} == {
                "Robot V2": True, "CNC Prototype": False}
            error, message = await call("delete_model", project="Robot V2")
            assert error and "Settings → Storage" in message  # no phone has it
            error, gone = await call("delete_model", project="CNC Prototype")
            assert not error and gone["freed"] == 0
            error, message = await call("get_bom", project="Nope")
            assert error and "CNC Prototype" in message
            error, made = await call("create_project", name="Trailer")
            assert not error and made["created"] and made["parts"] == 0
            error, again = await call("create_project", name="trailer")
            assert not error and again == {**made, "created": False}
            error, build = await call("get_build_plan", project="Robot V2")
            assert not error and build["revision"] == 1
            error, checked = await call("preview_build_plan", project="Robot V2", plan=build["plan"])
            assert not error and checked["steps"] == 1
            error, message = await call("set_build_plan", project="Robot V2", plan=build["plan"], base_revision=0)
            assert error and "changed this build plan" in message
            error, saved = await call("set_build_plan", project="Robot V2", plan=build["plan"], base_revision=1)
            assert not error and saved["revision"] == 2
    asyncio.run(tools())
    print("PASS MCP tools read, create a project, preview and propose, set prices and tags")

    assert "Was 18.90 TRY" in cli("price", "xt60", "21", "TRY")
    assert "url" in cli("price", "XT60", "21", "TRY", "--url", "http://shop.example.org", code=1)
    assert "amount" in cli("price", "XT60", "21,5", "TRY", code=1)
    assert "XT60: power, Connector" in cli("tag", "XT60", "Connector")
    cost = cli("cost", "CNC Prototype")
    assert "84.00 TRY" in cost and "1 of 2 parts priced. No price for: 608-2RS." in cost, cost
    http("POST", "commands", {"type": "tagPart", "id": str(uuid4()), "partID": "connector", "add": ["mine"]}, engineer)
    assert "engineer set this tag" in cli("tag", "XT60", "--remove", "mine", code=1)
    assert "XT60: power, mine" in cli("tag", "XT60", "--remove", "connector")
    book.write_text("code,quantity,name,category,price,currency,price_url,tags\n"
                    "N20-100,4,Motor,electronic,85.5,TRY,https://shop.example.org/n20,drive;power\n")
    cli("propose", "CNC Prototype", "--file", str(book))
    assert "85.5 TRY each" in cli("proposals") and "#drive" in cli("proposals")
    # The price moved on, but it's the same proposal.
    book.write_text(book.read_text().replace("85.5", "90"))
    assert "already proposed" in cli("propose", "CNC Prototype", "--file", str(book))
    print("PASS prices, tags and project cost from the command line")

    # Installed pieces: off the shelf, still the line's, and only the engineer moves them.
    def fitted():
        row = next(r for r in read("stock", "608-2RS"))
        line = next(r for r in read("bom", "CNC Prototype") if r["code"] == "608-2RS")
        return row["on_hand"], row["installed"], line["reserved"], line["installed"], line["to_buy"]
    cnc = next(r for r in read("bom", "CNC Prototype") if r["code"] == "608-2RS")["line_id"]
    http("POST", "commands", {"type": "receive", "id": str(uuid4()), "partID": "bearing", "lineID": cnc,
                              "quantity": "1"}, engineer)
    assert fitted() == (1, 0, 1, 0, 0)
    http("POST", "commands", {"type": "install", "id": str(uuid4()), "lineID": cnc, "quantity": "1"}, engineer)
    assert fitted() == (0, 1, 0, 1, 0) and "INSTALLED" in cli("bom", "CNC Prototype")
    step = json.loads(cli("diff", "CNC Prototype", "--part", "608-2RS", "-q", "3", "--json"))[0]
    assert (step["to_buy_before"], step["to_buy_after"]) == (0, 2)
    print("PASS installed parts leave what is on hand and still count for their project")

    # The iPhone's purchase, the CLI and the MCP server each leave their own name.
    request = Request(f"{origin}/v1/purchases", data=json.dumps({"id": str(uuid4()), "partID": "bearing", "quantity": 1}).encode(),
                      headers={"Content-Type": "application/json", "Authorization": f"Bearer {engineer}", "X-PartRun-Client": "ios"})
    urlopen(request, timeout=10).close()
    feed = read("activity", "--limit", "200")
    seen = {(e["command"], e["by"], e["via"]) for e in feed}
    assert {("receive", "engineer", "ios"), ("propose", "Test agent", "mcp"), ("propose", "Test agent", "cli"),
            ("proposeLine", "Test agent", "cli"), ("approve", "engineer", "cli"), ("reject", "engineer", "cli")} <= seen
    assert any(e["source"] == "https://example.org/commit/1" and e["agent_ref"] == "thread-7" for e in feed)
    assert read("activity", "--limit", "1")[0]["command"] == "receive"
    print("PASS attribution for iPhone, CLI and MCP")

    for flags in (["--install", "claude", "--install", "agents"],):
        cli("skill", *flags)
    skill = (home / ".claude/skills/partrun/SKILL.md").read_text()
    assert skill == (home / ".agents/skills/partrun/SKILL.md").read_text() == cli("skill")
    listed = terminal("agents", answers=[(prompt, key)])
    assert "Test agent" in listed
    terminal("login", "--server", origin, "--name", "Second", answers=[(prompt, key)])
    http("GET", "snapshot", token=agent, status=401)
    second = json.loads(saved.read_text())["token"]
    identity = http("GET", "agents", token=engineer)
    assert [a["name"] for a in identity] == ["Second"]
    terminal("agents", "--revoke", identity[0]["id"][:8], answers=[(prompt, key)])
    http("GET", "snapshot", token=second, status=401)
    assert "partrun login" in cli("bom", "Robot V2", code=3)
    cli("logout")
    assert not saved.exists()
    print("PASS skill install, token replacement, revocation and sign out")

    # A code from the app connects a computer without the recovery key.
    def code(token=None):
        return http("POST", "computers/code", token=token or engineer, status=201)["code"]

    def computers(token=None):
        return http("GET", "computers", token=token or engineer)

    def token_now():
        return json.loads(saved.read_text())["token"]

    here = ("--server", origin)
    assert "partrun login CODE" in cli("login", *here, code=1)
    assert "wrong, used or expired" in cli("login", "ABCD-EFGH", *here, "--yes", code=1)
    pairing = http("POST", "pairings", token=engineer, status=201)["code"]
    assert "wrong, used or expired" in cli("login", pairing, *here, "--yes", code=1)
    http("POST", "bridge/pair", {"code": code(), "name": "x"}, status=401)
    waiting = code()
    assert "--yes" in cli("login", waiting, *here, code=1)  # Refused before the code is spent.
    shown = terminal("login", waiting, *here, answers=[("Connect this computer to it?", "n")], code=1)
    assert "CNC Prototype, Robot V2, Trailer" in shown and computers() == [] and not saved.exists()
    http("POST", "computers", {"code": waiting, "name": "Again"}, status=401)
    shown = terminal("login", code().lower().replace("-", ""), *here, "--name", "Bench PC",
                     answers=[("Connect this computer to it?", "y")])
    assert "Recovery key" not in shown and "Bench PC" in shown
    first, bench = token_now(), computers()[0]
    assert saved.stat().st_mode & 0o777 == 0o600 and read("status")["role"] == "agent"
    assert (bench["name"], bench["access"], bench["messages"], bench["online"]) == ("Bench PC", True, False, False)
    assert computers()[0]["seen"] and "token" not in json.dumps(bench)
    # Connecting again renews the entry, even when the old token has run out, with a code or the recovery key.
    with ledger_checks.main.database() as db:
        db.execute("UPDATE agents SET expires_at = now() - interval '1 day' WHERE id=%s", (bench["id"],))
    assert "partrun login CODE" in cli("projects", code=3) and not computers()[0]["access"]
    cli("login", code(), *here, "--name", "Bench PC", "--yes")
    http("GET", "snapshot", token=first, status=401)
    assert [(c["id"], c["access"]) for c in computers()] == [(bench["id"], True)]
    terminal("login", *here, "--name", "Bench", answers=[(prompt, key)])
    assert [(c["id"], c["name"]) for c in computers()] == [(bench["id"], "Bench")]
    # Someone else's code can't move a connected computer to their workspace without a person agreeing.
    before = token_now()
    assert "another workspace" in cli("login", code(stranger["token"]), *here, "--yes", code=1)
    assert token_now() == before and computers(stranger["token"]) == [] and read("status")["role"] == "agent"
    terminal("login", code(stranger["token"]), *here, answers=[("Connect this computer to it?", "y")])
    http("GET", "snapshot", token=before, status=401)
    assert computers() == [] and len(computers(stranger["token"])) == 1
    http("DELETE", f"computers/{computers(stranger['token'])[0]['id']}", token=engineer, status=404)
    cli("logout")
    assert computers(stranger["token"]) == [] and not saved.exists()
    # Ten guesses a minute at most: the address is limited, whichever route it tries.
    ledger_checks.main.windows.clear()
    guesses = [("computers", 401)] * 5 + [("bridge/pair", 401)] * 5 + [("computers", 429), ("bridge/pair", 429)]
    for path, status in guesses:
        http("POST", path, {"code": "ABCDEFGH", "name": "x"}, status=status)
    print("PASS connect a computer with a code: confirmed, single use, renewed, never moved silently, rate limited")

    # A replaced recovery key ends every other way in, and leaves other accounts alone.
    ledger_checks.main.windows.clear()
    cli("login", code(), *here, "--name", "Bench PC", "--yes")
    bench = token_now()
    with ledger_checks.main.database() as db:
        db.execute("""INSERT INTO agents (id, account_id, name, token_hash, expires_at)
            SELECT gen_random_uuid(), account_id, 'Long gone', '\\x00', now() - interval '1 day' FROM agents LIMIT 1""")
    http("POST", "recovery", {"key": key}, bench, 403)
    http("POST", "recovery/confirm", {"key": key}, bench, 403)
    replaced = http("POST", "recovery", {"key": key}, engineer, 201)["recoveryKey"]
    # Too late: the new key ran out, so the old one stays.
    with ledger_checks.main.database() as db:
        db.execute("UPDATE recovery_changes SET expires_at = now()")
    http("POST", "recovery/confirm", {"key": replaced}, engineer, 409)
    http("POST", "sessions", {"key": replaced}, status=401)
    assert read("projects")
    waiting, others = [code(), http("POST", "pairings", token=engineer, status=201)["code"]], code(stranger["token"])
    replaced = http("POST", "recovery", {"key": key}, engineer, 201)["recoveryKey"]
    done = http("POST", "recovery/confirm", {"key": replaced}, engineer)
    assert done["computers"] == ["Bench PC"]
    for token in (engineer, bench):
        http("GET", "workspace", token=token, status=401)
    http("POST", "computers", {"code": waiting[0], "name": "x"}, status=401)
    http("POST", "bridge/pair", {"code": waiting[1], "name": "x"}, status=401)
    assert "partrun login CODE" in cli("projects", code=3)
    assert "doesn't match" in terminal("agents", answers=[(prompt, key)], code=1)
    assert "[]" == json.dumps(http("GET", "computers", token=done["token"]))
    http("GET", "workspace", token=stranger["token"])
    http("POST", "computers", {"code": others, "name": "Theirs"}, status=201)
    key, engineer = replaced, done["token"]
    # The same computer connects again as a new one, with messages off.
    cli("login", code(), *here, "--name", "Bench PC", "--yes")
    assert [(c["name"], c["messages"]) for c in computers()] == [("Bench PC", False)]
    assert "Bench PC" in terminal("agents", answers=[(prompt, key)])

    # Requests let in just before the change can't leave a way in behind it, whichever comes first.
    for first_in in ("confirm", "others"):
        ledger_checks.main.windows.clear()
        second = http("POST", "sessions", {"key": key})["token"]
        spare = code()
        replaced = http("POST", "recovery", {"key": key}, engineer, 201)["recoveryKey"]
        jobs = {"confirm": lambda: attempt("recovery/confirm", {"key": replaced}, engineer),
                "sign in": lambda: attempt("sessions", {"key": key}),
                "code": lambda: attempt("computers/code", None, second),
                "pairing": lambda: attempt("pairings", None, second),
                "agent": lambda: attempt("agents", {"name": "Late"}, second),
                "connect": lambda: attempt("computers", {"code": spare, "name": "Late"}),
                "start again": lambda: attempt("recovery", {"key": key}, second)}

        def attempt(path, body, token=None):
            request = Request(f"{origin}/v1/{path}", method="POST", data=json.dumps(body).encode() if body else b"",
                              headers={"Content-Type": "application/json", "Authorization": f"Bearer {token or ''}",
                                   "X-PartRun-Device": str(uuid4())})
            try:
                with urlopen(request, timeout=20) as response:
                    return response.status, json.loads(response.read())
            except HTTPError as error:
                with error:
                    return error.code, json.loads(error.read())

        late = [j for j in jobs if j != "confirm" and (first_in == "confirm" or j != "start again")]
        order = ["confirm", *late] if first_in == "confirm" else [*late, "confirm"]
        with ThreadPoolExecutor(len(order)) as pool, ledger_checks.main.database() as db:
            db.execute("SELECT 1 FROM accounts WHERE id = %s FOR NO KEY UPDATE", (done["accountID"],))
            running = {}
            for name in order:
                running[name] = pool.submit(jobs[name])
                time.sleep(0.15)
            db.commit()
            results = {name: job.result(30) for name, job in running.items()}
        assert results["confirm"][0] == 200, results
        assert not {500, 503} & {status for status, _ in results.values()}, results
        if first_in == "confirm":
            assert {status for name, (status, _) in results.items() if name != "confirm"} == {401}, results
        engineer = results["confirm"][1]["token"]
        with ledger_checks.main.database() as db:
            left = {table: db.execute(f"SELECT count(*) AS n FROM {table} WHERE account_id = %s",
                                      (done["accountID"],)).fetchone()["n"]
                    for table in ("sessions", "agents", "pairings", "recovery_changes")}
        assert left == {"sessions": 1, "agents": 0, "pairings": 0, "recovery_changes": 0}, (first_in, left, results)
        for _, body in results.values():
            if body.get("token") and body["token"] != engineer:
                http("GET", "workspace", token=body["token"], status=401)
        key = replaced
    http("GET", "workspace", token=stranger["token"])
    print("PASS a replaced recovery key: read back first, ends all other access at once, even for requests under way")


if __name__ == "__main__":
    with ledger_checks.serve() as (origin, _), tempfile.TemporaryDirectory() as home:
        run(origin, Path(home))
