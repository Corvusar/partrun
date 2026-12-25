import json

import httpx
import pytest

from partrun import api
from partrun.api import Client, Problem, check_origin
from partrun.workspace import Change, NewPart, Workspace, create_project, read_csv, submit, write_csv


def snapshot(**extra):
    part = {"name": "Sealed bearing", "spec": "", "unit": "each", "metadata": {"category": "mechanical", "manufacturer": "SKF"}}
    line = {"project_id": "robot", "reference": "Hub", "revision": 2}
    return {
        "workspaceID": "w", "cursor": 4,
        "projects": [{"id": "robot", "name": "Robot V2"}, {"id": "cnc", "name": "CNC"}],
        "parts": [{"id": "b", "code": "608-2RS", **part}, {"id": "z", "code": "608-ZZ", **part},
                  {"id": "d1", "code": "DUP", **part}, {"id": "d2", "code": "dup", **part}],
        "demand": [{"id": "l1", "part_id": "b", "quantity": "4", **line},
                   {"id": "l2", "part_id": "d1", "quantity": "1", **line},
                   {"id": "old", "part_id": "z", "quantity": "0", **line}],
        "balances": [{"id": "l1", "reserved": "1", "ordered": "2", "incoming": "2", "to_buy": "1"},
                     {"id": "l2", "reserved": "0", "ordered": "0", "incoming": "0", "to_buy": "1"},
                     {"id": "old", "reserved": "0", "ordered": "0", "incoming": "0", "to_buy": "0"}],
        "receipts": [{"id": "r1", "part_id": "b", "quantity": "3", "review": False},
                     {"id": "r2", "part_id": "b", "quantity": "9", "review": True}],
        "receipt_reversals": [{"receipt_id": "r2"}],
        "allocations": [{"receipt_id": "r1", "quantity": "1"}], "proposals": [], **extra}


@pytest.fixture
def workspace():
    return Workspace(snapshot())


def test_installed_pieces_are_used_up():
    balances = [{"id": "l1", "reserved": "1", "installed": "2", "ordered": "0", "incoming": "0", "to_buy": "1"},
                *snapshot()["balances"][1:]]
    data = Workspace(snapshot(balances=balances, allocations=[{"receipt_id": "r1", "quantity": "3", "installed": "2"}]))
    row = next(r for r in data.stock() if r["code"] == "608-2RS")
    assert (row["on_hand"], row["free"], row["installed"]) == (1, 0, 2)
    line = next(r for r in data.lines() if r["line_id"] == "l1")
    assert (line["installed"], line["reserved"], line["to_buy"]) == (2, 1, 1)
    # Two are in the build and one is reserved, so six needs three more.
    assert only(data.plan("Robot V2", [Change(part="608-2RS", quantity=6)]))["to_buy_after"] == 3
    # An older server sends no counts of installed pieces.
    assert next(r for r in Workspace(snapshot()).stock() if r["code"] == "608-2RS")["installed"] == 0


def only(steps):
    assert len(steps) == 1
    return steps[0]


def test_reads_stock_without_reversed_receipts(workspace):
    row = next(r for r in workspace.stock("608-2rs"))
    assert (row["on_hand"], row["free"], row["needs_review"]) == (3, 2, False)
    assert [r["code"] for r in workspace.lines("robot")] == ["608-2RS", "DUP"]


def test_change_counts_stock_and_orders(workspace):
    step = only(workspace.plan("robot v2", [Change(part="608-2rs", quantity=6)]))
    # 3 more than reserved and ordered, less the 2 free that approval reserves first.
    assert step["free_stock"] == 2
    assert (step["action"], step["to_buy_before"], step["to_buy_after"]) == ("change", 1, 1)
    assert step["command"] == {"type": "propose", "lineID": "l1", "baseRevision": 2, "partID": "b", "quantity": "6"}


def test_unchanged_line_sends_nothing(workspace):
    step = only(workspace.plan("Robot V2", [Change(part="b", quantity=4, reference="Hub")]))
    assert step["action"] == "none" and step["command"] is None


def test_complete_removes_only_unlisted_parts(workspace):
    steps = workspace.plan("Robot V2", [Change(part="b", quantity=4)], complete=True)
    assert [(s["code"], s["action"]) for s in steps] == [("608-2RS", "none"), ("DUP", "remove")]


def test_swap_starts_from_zero_coverage(workspace):
    step = only(workspace.plan("Robot V2", [Change(part="b", quantity=4, swap_to="608-ZZ")]))
    assert (step["action"], step["replaces"], step["code"], step["to_buy_after"]) == ("swap", "608-2RS", "608-ZZ", 4)
    assert step["command"]["partID"] == "z"


@pytest.mark.parametrize("project,change,message", [
    ("Robot V2", Change(part="DUP", quantity=1), "Several parts"),
    ("Robot V2", Change(part="NEW", quantity=1), "isn't in the catalog"),
    ("Robot V2", Change(part="608-ZZ", quantity=0), "nothing to remove"),
    ("Robot V2", Change(part="b", quantity=5, base_revision=1), "revision 2"),
    ("Robot V2", Change(part="b", quantity=5, swap_to="d1"), "already uses"),
    ("Robot V2", Change(part="608-2RS", quantity=5, new_part=NewPart(name="B", category="mechanical", manufacturer="NSK")),
     "different manufacturer"),
    ("Nope", Change(part="b", quantity=1), "Projects: CNC, Robot V2"),
])
def test_refuses_unsafe_plans(workspace, project, change, message):
    with pytest.raises(Problem, match=message):
        workspace.plan(project, [change])


def test_same_part_twice_is_refused(workspace):
    with pytest.raises(Problem, match="more than once"):
        workspace.plan("Robot V2", [Change(part="b", quantity=1), Change(part="608-2RS", quantity=2)])


def test_csv_round_trip_changes_nothing(workspace):
    lines = workspace.lines("robot")
    lines[0]["reference"] = "=Hub"
    text = write_csv(lines)
    assert '"\'=Hub"' in text
    changes = read_csv("﻿" + text, "Robot V2")
    assert changes[0].reference == "=Hub" and changes[0].base_revision == 2
    changes[0].reference = None
    assert {s["action"] for s in workspace.plan("Robot V2", changes)} == {"none"}


@pytest.mark.parametrize("text,message", [
    ("code,qty\nA,1\n", "Unknown columns: qty"),
    ("code,quantity\nA,1.5\n", "line 2: quantity must be a whole number"),
    ("code,quantity\nA,-1\n", "whole number"),
    ("code,quantity\nA\n", "different number of cells"),
    ("project,code,quantity\nCNC,A,1\n", "belongs to project CNC"),
    ("code,quantity,unit\nA,1,m\n", "whole pieces"),
    ("code,quantity,name,category\nA,1,Thing,wood\n", "category"),
    ("code,quantity\n", "no parts"),
])
def test_csv_errors_name_the_line(text, message):
    with pytest.raises(Problem, match=message):
        read_csv(text, "Robot V2")


def test_resending_skips_pending_proposals():
    pending = {"id": "p", "line_id": "l1", "base_revision": 2, "part_id": "b", "quantity": "6", "reference": None,
               "project_id": None, "part": None, "approved_by": None, "rejected_by": None, "author": "agent"}
    step = only(Workspace(snapshot(proposals=[pending])).plan("robot", [Change(part="b", quantity=6)]))
    assert step["already_proposed"]
    submit(None, [step])  # nothing to send, so no client is needed
    step = only(Workspace(snapshot(proposals=[{**pending, "rejected_by": "w"}])).plan("robot", [Change(part="b", quantity=6)]))
    assert not step["already_proposed"]


def test_stale_proposals_are_marked():
    item = {"id": "p", "line_id": "l1", "base_revision": 1, "part_id": "b", "quantity": "6", "reference": None,
            "project_id": None, "part": None, "approved_by": None, "rejected_by": None, "author": None}
    assert only(Workspace(snapshot(proposals=[item])).pending())["stale"]


@pytest.mark.parametrize("origin", ["http://example.com", "https://u:p@example.com", "https://x.com?a=1", "ftp://x", "", "https://[x"])
def test_refuses_unsafe_servers(origin):
    with pytest.raises(Problem):
        check_origin(origin)


def client_with(handler):
    client = Client("https://parts.example", "t")
    client.http = httpx.Client(transport=httpx.MockTransport(handler))
    return client


def test_lost_reply_repeats_the_same_command(monkeypatch):
    monkeypatch.setattr(api.time, "sleep", lambda _: None)
    seen = []

    def handler(request):
        seen.append(json.loads(request.content)["id"])
        if len(seen) == 1:
            raise httpx.ReadError("lost")
        return httpx.Response(200, json={"cursor": 1})

    client_with(handler).command({"id": "same"})
    assert seen == ["same", "same"]


@pytest.mark.parametrize("status,body,code", [
    (401, {"detail": "unauthorized"}, "signed_out"),
    (404, {"detail": "Not Found"}, "old_server"),
    (409, {"detail": {"code": "stale_revision", "current": 3}}, "stale_revision"),
    (502, None, "server_error"),
    (302, None, "server_error"),
])
def test_server_errors(status, body, code):
    reply = httpx.Response(status, json=body) if body else httpx.Response(status, text="<html>")
    with pytest.raises(Problem) as caught:
        client_with(lambda _: reply).get("v1/snapshot")
    assert caught.value.code == code


def test_credentials_are_private(tmp_path, monkeypatch):
    monkeypatch.setattr(api, "credentials_path", lambda: tmp_path / "partrun" / "credentials.json")
    monkeypatch.delenv("PARTRUN_TOKEN", raising=False)
    path = api.save_credentials("https://parts.example", "secret")
    assert path.stat().st_mode & 0o777 == 0o600 and path.parent.stat().st_mode & 0o777 == 0o700
    assert api.load_credentials() == {"server": "https://parts.example", "token": "secret"}


def test_a_plan_uses_its_own_projects_proposal_for_a_shared_new_part():
    def proposal(key, project, part_id=None, quantity="2"):
        part = None if part_id else {"code": "M4-NUT", "name": "Nut", "category": "mechanical"}
        return {"id": key, "project_id": project, "line_id": None, "part_id": part_id, "part": part, "quantity": quantity,
                "reference": "", "base_revision": None, "author": "a", "approved_by": None, "rejected_by": None}

    plates = {"plates": [{"id": "A", "items": [{"partID": "m4-nut", "quantity": 2}]}]}
    both = Workspace(snapshot(proposals=[proposal("p1", "robot"), proposal("p2", "cnc")]))
    resolved, summary = both.resolve_plan("CNC", plates)
    assert resolved["plates"][0]["items"][0]["partID"] == "p2" and summary["notes"] == []
    # Two proposals in other projects stay ambiguous.
    with pytest.raises(Problem, match="Several proposed"):
        both.part_key("M4-NUT", "other")
    # An open proposal for a catalog part counts toward the project's BOM.
    waiting = Workspace(snapshot(proposals=[proposal("p3", "cnc", part_id="z")]))
    resolved, summary = waiting.resolve_plan("CNC", {"plates": [{"id": "A", "items": [{"partID": "608-ZZ", "quantity": 2}]}]})
    assert resolved["plates"][0]["items"][0]["partID"] == "z" and summary["notes"] == []


class Racing:
    """A server where another device creates the project between the read and the command."""
    def __init__(self):
        self.projects = []

    def get(self, _):
        return snapshot(projects=self.projects, demand=[], balances=[])

    def command(self, _):
        self.projects = [{"id": "theirs", "name": "Rover"}]
        raise Problem("taken", "duplicate_project")


def test_a_project_created_meanwhile_is_reused():
    assert create_project(Racing(), "rover") == {
        "project": "Rover", "project_id": "theirs", "parts": 0, "parts_to_buy": 0, "parts_to_print": 0, "created": False}


def test_missing_print_details_are_a_warning():
    printed = {"id": "rim", "code": "Rim", "name": "Rim", "spec": "", "unit": "each", "metadata": {"category": "printed"}}
    data = snapshot()
    data["parts"].append(printed)
    waiting = {"id": "p1", "project_id": "cnc", "line_id": None, "part_id": None, "quantity": "2", "reference": "",
               "part": {"code": "Tyre", "name": "Tyre", "category": "printed", "material": "TPU"},
               "base_revision": None, "author": "a", "approved_by": None, "rejected_by": None}
    workspace = Workspace({**data, "proposals": [waiting]})
    step = only(workspace.plan("CNC", [Change(part="Rim", quantity=4)]))
    assert step["action"] == "add" and step["missing_print_details"] == ["material", "nozzle", "settings"]
    # A bought part has nothing to print, and a removed one no longer matters.
    assert "missing_print_details" not in only(workspace.plan("CNC", [Change(part="608-2RS", quantity=1)]))
    new = NewPart(name="Lid", category="printed", material="PETG")
    assert only(workspace.plan("CNC", [Change(part="Lid", quantity=1, new_part=new)]))["missing_print_details"] == [
        "nozzle", "settings"]

    _, summary = workspace.resolve_plan("CNC", {})
    assert summary["missing_print_details"] == [{"part": "Tyre", "missing": ["nozzle", "settings"]}]
    assert "Not on a plate: Tyre." in summary["notes"] and any("nozzle or settings for: Tyre" in n for n in summary["notes"])
    spec = {"partID": "Tyre", "nozzle": "0.6", "settings": {"walls": "2"}}
    resolved, summary = workspace.resolve_plan("CNC", {"parts": [spec]})
    assert summary["missing_print_details"] == [] and summary["notes"] == ["Not on a plate: Tyre."]
    # A plate's settings count for the parts on it.
    plate = {"id": "A", "material": "TPU", "nozzle": "0.6", "settings": {"walls": "2"}, "items": [{"partID": "Tyre", "quantity": 2}]}
    assert workspace.resolve_plan("CNC", {"plates": [plate]})[1]["notes"] == []
    # Proposed again after its details were saved: nothing is missing.
    saved = Workspace({**data, "proposals": [waiting], "build_plans": [{"id": "cnc", "revision": 1, "author": "a", "plan": resolved}]})
    again = NewPart(name="Tyre", category="printed", material="TPU")
    assert "missing_print_details" not in only(saved.plan("CNC", [Change(part="Tyre", quantity=2, new_part=again)]))


def test_cost_uses_payments_then_estimates_and_never_adds_currencies():
    data = snapshot(
        receipts=[{"id": "r1", "part_id": "b", "quantity": "4", "review": False, "paid": "10", "currency": "EUR"},
                  {"id": "r2", "part_id": "b", "quantity": "1", "review": False, "paid": None, "currency": None}],
        receipt_reversals=[],
        allocations=[{"receipt_id": "r1", "line_id": "l1", "quantity": "2"}, {"receipt_id": "r2", "line_id": "l1", "quantity": "1"}])
    data["parts"][0]["price"] = {"amount": "3", "currency": "TRY", "at": "2026-12-25T00:00:00Z", "by": "Codex"}
    cost = Workspace(data).cost("robot v2")
    # Two of four pieces cost half of what the receipt did. The piece with no payment is estimated like the missing one.
    assert (cost["paid"], cost["estimated"]) == ({"EUR": "5.00"}, {"TRY": "6.00"})
    assert cost["total"] == {"EUR": "5.00", "TRY": "6.00"}
    assert (cost["parts"], cost["priced"], cost["unpriced"]) == (2, 1, ["DUP"])
    # An older server sends no prices at all.
    assert Workspace(snapshot()).cost("Robot V2")["total"] == {}


def test_printed_parts_are_not_shopping():
    data = snapshot()
    data["parts"][0] |= {"metadata": {"category": "printed"}, "tags": [{"name": "Wheel", "by": None}]}
    data["build_plans"] = [{"id": "robot", "revision": 1, "author": None, "plan": {
        "plates": [{"id": "p", "material": "PETG", "nozzle": "0.4", "items": [{"partID": "b", "quantity": 4}]}],
        "parts": [{"partID": "b", "mesh": "Hub"}], "steps": []}}]
    data = Workspace(data)
    assert [r["code"] for r in data.missing()] == ["DUP"]
    row = only(data.unprinted("robot"))
    assert (row["code"], row["to_print"], row["printing"]) == ("608-2RS", 3, 2)
    assert [(p["parts_to_buy"], p["parts_to_print"]) for p in data.project_list()] == [(0, 0), (1, 1)]
    free = only(data.stock(category="printed", tag="wheel", free=True))
    assert free["printed_in"] == [{"project": "Robot V2", "material": "PETG", "nozzle": "0.4", "mesh": "Hub"}]
    assert data.stock(tag="fastener") == [] and only(data.stock("whee"))["tags"] == ["Wheel"]


@pytest.mark.parametrize("cells, message", [
    ("B1,1,Bolt,mechanical,12;5,TRY,,", "price.amount"),
    ("B1,1,Bolt,mechanical,12,,,", "price.currency"),
    ("608-2RS,1,,,12,TRY,,", "partrun price"),
])
def test_csv_prices_are_checked(cells, message):
    with pytest.raises(Problem, match=message):
        read_csv("code,quantity,name,category,price,currency,price_url,tags\n" + cells, "Robot V2")


def test_csv_gives_a_new_part_its_price_and_tags():
    change = only(read_csv("code,quantity,name,category,price,currency,price_url,tags\n"
                           "B1,1,Bolt,mechanical,0.35,try,https://shop.example.org/b1,fastener; M3\n", "Robot V2"))
    assert change.new_part.price.model_dump() == {"amount": "0.35", "currency": "TRY", "url": "https://shop.example.org/b1"}
    assert change.new_part.tags == ["fastener", "M3"]
    # For a part the catalog has, they are left alone, and the preview says so.
    known = Change(part="608-2RS", quantity=5, new_part=change.new_part)
    assert "Set those directly" in only(Workspace(snapshot()).plan("Robot V2", [known]))["note"]
