"""Terminal commands. Agents can run all of them except the ones that ask for the recovery key."""
import json
import platform
import re
import sys
import time
from contextlib import contextmanager
from datetime import datetime
from enum import Enum
from getpass import getpass
from importlib.resources import files
from pathlib import Path
from typing import Annotated, Optional
from uuid import uuid4

import typer

from partrun import __version__, bridge, bundle
from partrun.api import (CONNECT, HOSTED, KEY, Client, Problem, check_origin, connect, credentials_path, load_credentials,
                         save_credentials, saved_credentials)
from partrun.codex import AgentError, Codex
from partrun.workspace import (Change, PartPrice, Workspace, create_project, delete_model, explain, gap_notes,
                               model_storage, public, read_csv, send_plan, set_prices, submit, tag_part, write_csv)


class Commands(typer.core.TyperGroup):
    def invoke(self, ctx):
        try:
            return super().invoke(ctx)
        except Problem as problem:
            for line in str(problem).splitlines():
                typer.echo(f"error: {clean(line)}", err=True)
            raise typer.Exit({"signed_out": 3}.get(problem.code, 1)) from None


app = typer.Typer(cls=Commands, no_args_is_help=True, pretty_exceptions_enable=False, rich_markup_mode=None,
                  help="Read PartRun projects and stock, and propose BOM changes. "
                       "Agents propose. The engineer applies.")
Json = Annotated[bool, typer.Option("--json", help="Print JSON for scripts and agents.")]
Project = Annotated[str, typer.Argument(help="Project name or ID.")]


class Category(str, Enum):
    mechanical = "mechanical"
    electronic = "electronic"
    printed = "printed"


def clean(value):
    """Names come from other people and tools. Keep terminal control codes out of the output."""
    return "".join(c if c.isprintable() else " " for c in str(value))


def show_json(data):
    typer.echo(json.dumps(data, indent=2, ensure_ascii=True))


def table(headers, rows, empty):
    if not rows:
        typer.echo(empty)
        return
    cells = [headers, *[[clean(c) for c in row] for row in rows]]
    widths = [max(len(row[i]) for row in cells) for i in range(len(headers))]
    for row in cells:
        typer.echo("  ".join(c.ljust(w) for c, w in zip(row, widths)).rstrip())


def workspace():
    with connect() as client:
        return Workspace.read(client)


@contextmanager
def engineer(origin, expected=None):
    """A short session from the recovery key. It is never saved, so an agent can't reuse it."""
    if not (sys.stdin.isatty() and sys.stderr.isatty()):
        raise Problem("This needs the engineer's recovery key. Run it yourself in a terminal.", "engineer_required")
    # Unlike click's prompt, getpass turns echo off before it asks.
    key = getpass("Recovery key (hidden): ").strip()
    if not KEY.fullmatch(key):
        raise Problem("That isn't a PartRun recovery key. It starts with prk1.", "invalid_key")
    with Client(origin) as client:
        login = client.call("POST", "v1/sessions", {"key": key})
        if expected and login["accountID"] != expected:
            client.http.headers["Authorization"] = f"Bearer {login['token']}"
            client.call("DELETE", "v1/session")
            raise Problem("This key belongs to a different account from the one this machine uses.", "wrong_account")
        client.http.headers["Authorization"] = f"Bearer {login['token']}"
        try:
            yield client
        finally:
            try:
                client.call("DELETE", "v1/session")
            except Problem:
                typer.echo("Couldn't end the temporary session. It expires in 30 days.", err=True)


# Access

@app.command()
def login(code: Annotated[Optional[str], typer.Argument(help="The code from the PartRun app: Settings → Computers. "
                                                        "Leave it out to use your recovery key.")] = None,
          server: Annotated[str, typer.Option(help="Your server, if you host your own.")] = HOSTED,
          name: Annotated[Optional[str], typer.Option(help="What to call this computer in the app.")] = None,
          yes: Annotated[bool, typer.Option("--yes", help="Skip the confirmation, for a code you trust.")] = False):
    """Connect this computer, with a code from the app. It can then read, propose and create projects."""
    server = check_origin(server)
    body = {"name": (name or platform.node() or "Computer").strip()[:100]}
    try:
        previous = saved_credentials()
    except Problem:
        previous = None
    if previous and previous["server"] == server:
        # The same account renews this computer's entry instead of adding another.
        body["previous"] = previous["token"]
    if code:
        if not yes and not sys.stdin.isatty():
            raise Problem("Confirm the workspace in a terminal, or pass --yes.", "confirm_required")
        with Client(server) as client:
            access = client.call("POST", "v1/computers", {**body, "code": code})
    else:
        if not sys.stdin.isatty():
            raise Problem(f"This needs a terminal, or a code. {CONNECT}", "engineer_required")
        with engineer(server) as client:
            access = client.call("POST", "v1/agents", body)
    projects = ", ".join(clean(p) for p in access.get("projects", [])) or "no projects yet"
    try:
        # A code decides whose workspace this computer writes to, so a stranger's code must not slip through.
        if code and not access["renewed"]:
            if yes and previous and still_connected(previous):
                raise Problem("This computer is connected to another workspace. Disconnect it first with: partrun logout",
                              "already_connected")
            if not yes:
                typer.echo(f"The code belongs to a workspace on {server} with: {projects}.")
                typer.confirm("Connect this computer to it?", abort=True)
        try:
            path = save_credentials(server, access["token"])
        except OSError as error:
            raise Problem(f"Couldn't save access to {credentials_path()}: {error.strerror}") from error
    except BaseException:
        end_access({"server": server, "token": access["token"]})
        raise
    if previous and not access["renewed"]:
        end_access(previous)
        forget_messages()
    typer.echo(f"Connected as “{clean(access['name'])}” until {access['expires'][:10]}. Saved in {path}")
    if code:
        typer.echo(f"Workspace: {projects}.")
    typer.echo("This computer can read the workspace, create projects and propose changes. You approve them in the app.")


def still_connected(saved):
    try:
        with Client(saved["server"], saved["token"]) as client:
            client.get("v1/session")
    except Problem as problem:
        return problem.code != "signed_out"
    return True


def end_access(saved):
    try:
        with Client(saved["server"], saved["token"]) as client:
            client.call("DELETE", "v1/session")
    except Problem:
        pass


def forget_messages():
    """Disconnecting a computer also ends its access to messages. One paired with its own code keeps it."""
    config = bridge.load_config()
    if config and config.get("computer"):
        bridge.forget()


@app.command()
def logout():
    """Disconnect this computer: end its access, and its messages if they are on."""
    saved = saved_credentials()
    if not saved:
        typer.echo("Not signed in.")
        return
    try:
        with Client(saved["server"], saved["token"]) as client:
            client.call("DELETE", "v1/session")
    except Problem as problem:
        if problem.code != "signed_out":
            raise
    credentials_path().unlink(missing_ok=True)
    forget_messages()
    typer.echo("Signed out.")


@app.command()
def status(as_json: Json = False):
    """Show which server and identity this machine uses."""
    with connect() as client:
        data = {"server": client.origin, **client.get("v1/session")}
    if as_json:
        show_json(data)
    else:
        typer.echo(f"{data['server']}\n{data['role']}: {clean(data['name'] or 'recovery key')}, until {data['expires'][:10]}")


@app.command()
def agents(revoke: Annotated[Optional[str], typer.Option(metavar="ID", help="Disconnect one by ID.")] = None):
    """List or disconnect the computers that can read your workspace. The app does this too. Needs the recovery key."""
    saved = load_credentials()
    with engineer(saved["server"] if saved else HOSTED) as client:
        rows = client.get("v1/agents")
        if revoke:
            chosen = pick(rows, revoke, "computer")
            client.call("DELETE", f"v1/agents/{chosen['id']}")
            typer.echo(f"Disconnected {clean(chosen['name'])}.")
            return
    table(["ID", "NAME", "CREATED", "EXPIRES"],
          [[r["id"][:8], r["name"], r["created"][:10], r["expires"][:10]] for r in rows], "No computers.")


# Read

projects_app = typer.Typer(help="List projects and how many parts each still has to buy and print, or create one.")
app.add_typer(projects_app, name="projects")


@projects_app.callback(invoke_without_command=True)
def projects(context: typer.Context, as_json: Json = False):
    if context.invoked_subcommand:
        return
    rows = workspace().project_list()
    if as_json:
        show_json(rows)
    else:
        table(["PROJECT", "PARTS", "STILL TO BUY", "STILL TO PRINT"],
              [[r["project"], r["parts"], r["parts_to_buy"], r["parts_to_print"]] for r in rows],
              "No projects yet. Create one with: partrun projects create NAME")


@projects_app.command("create")
def projects_create(name: Annotated[str, typer.Argument(help="What to call it, such as “Robot V2”.")],
                    as_json: Json = False):
    """Create an empty project. If the name is already in use, that project is kept as it is."""
    with connect() as client:
        row = create_project(client, name)
    if as_json:
        show_json(row)
    elif row["created"]:
        typer.echo(f"Created “{clean(row['project'])}”. It's on the engineer's phone after its next sync.")
    else:
        typer.echo(f"“{clean(row['project'])}” already exists, with {row['parts']} parts. Nothing was changed.")


@app.command()
def bom(project: Project, as_json: Json = False,
        as_csv: Annotated[bool, typer.Option("--csv", help="Print CSV that diff and propose can read back.")] = False):
    """Show what a project needs, and how much of it is covered."""
    data = workspace()
    rows = data.lines(data.project(project))
    if as_csv:
        sys.stdout.write(write_csv(rows).replace("\r\n", "\n"))
    elif as_json:
        show_json(rows)
    else:
        table(["PART", "NAME", "NEED", "INSTALLED", "RESERVED", "INCOMING", "TO BUY", "REV", "REFERENCE"],
              [[r["code"], r["name"], r["quantity"], r["installed"], r["reserved"], r["incoming"], r["to_buy"], r["revision"],
                r["reference"]] for r in rows], "This project has no parts yet.")


@app.command()
def missing(project: Annotated[Optional[str], typer.Option("--project", "-p", help="Only this project.")] = None,
            to_print: Annotated[bool, typer.Option("--printed", help="List printed parts not made yet instead.")] = False,
            as_json: Json = False):
    """List what is left to buy, one row per part across projects."""
    data = workspace()
    key = data.project(project) if project else None
    unprinted = data.unprinted(key)
    rows = unprinted if to_print else data.missing(key)
    if as_json:
        show_json(rows)
    elif to_print:
        table(["PART", "NAME", "TO PRINT", "PRINTING", "FREE STOCK", "FOR"],
              [[r["code"], r["name"], r["to_print"], r["printing"], r["free_stock"],
                ", ".join(f"{name} ({n})" for name, n in r["projects"].items())] for r in rows], "Everything is printed.")
    else:
        table(["PART", "NAME", "TO BUY", "FREE STOCK", "FOR"],
              [[r["code"], r["name"], r["to_buy"], r["free_stock"],
                ", ".join(f"{name} ({n})" for name, n in r["projects"].items())] for r in rows], "Nothing left to buy.")
        if unprinted:
            typer.echo(f"{len(unprinted)} printed parts aren't made yet. List them with: partrun missing --printed")


@app.command()
def stock(query: Annotated[Optional[str], typer.Argument(help="Part of a number, name, spec, maker or tag.")] = None,
          category: Annotated[Optional[Category], typer.Option("--category", "-c")] = None,
          tag: Annotated[Optional[str], typer.Option("--tag", "-t", help="Only parts with this tag.")] = None,
          free: Annotated[bool, typer.Option("--free", help="Only parts with pieces no project has reserved.")] = False,
          as_json: Json = False):
    """Search the catalog, with what is on hand, free, on order, needed and already installed. Printed parts are in it too."""
    rows = workspace().stock(query, category and category.value, tag, free)
    if as_json:
        show_json(rows)
    else:
        table(["PART", "NAME", "ON HAND", "FREE", "INCOMING", "NEEDED", "INSTALLED", "TAGS", "SPEC", ""],
              [[r["code"], r["name"], r["on_hand"], r["free"], r["incoming"], r["needed"], r["installed"],
                ", ".join(r["tags"]), r["spec"],
                "needs review" if r["needs_review"] else ""] for r in rows], "No matching parts.")


@app.command()
def cost(project: Project, as_json: Json = False):
    """Show what a project has cost, and what the rest should cost. Each currency has its own total."""
    data = workspace().cost(project)
    if as_json:
        return show_json(data)
    table(["PART", "NAME", "NEED", "PAID", "ESTIMATED"],
          [[r["code"], r["name"], r["quantity"], amounts(r["paid"]), amounts(r["estimated"])] for r in data["lines"]],
          "This project has no parts yet.")
    for title in ("paid", "estimated", "total"):
        typer.echo(f"{title.capitalize()}: {amounts(data[title]) or 'nothing yet'}")
    typer.echo(clean(f"{data['priced']} of {data['parts']} parts priced."
                     + (f" No price for: {', '.join(data['unpriced'])}." if data["unpriced"] else "")))


def amounts(values):
    return " + ".join(f"{amount} {currency}" for currency, amount in values.items())


@app.command()
def price(part: Annotated[str, typer.Argument(help="Part number or ID.")],
          amount: Annotated[str, typer.Argument(help="Price of one piece, such as 12.50.")],
          currency: Annotated[str, typer.Argument(help="The currency the page shows, such as TRY.")],
          url: Annotated[Optional[str], typer.Option(help="HTTPS link to the product page.")] = None,
          as_json: Json = False):
    """Record what one piece costs now, as an estimate. Read it from the live product page, not from a search result."""
    try:
        wanted = PartPrice(part=part, amount=amount, currency=currency, url=url)
    except ValueError as error:
        raise Problem(explain(error), "invalid_price") from error
    with connect() as client:
        row = set_prices(client, [wanted])[0]
    show_json(row) if as_json else typer.echo(clean(
        f"{row['code']}: {row['price']['amount']} {row['price']['currency']} each."
        + (f" Was {row['was']['amount']} {row['was']['currency']}, from {row['was']['at'][:10]}." if row["was"] else "")))


@app.command()
def tag(part: Annotated[str, typer.Argument(help="Part number or ID.")],
        tags: Annotated[Optional[list[str]], typer.Argument(help="Tags to add.")] = None,
        remove: Annotated[Optional[list[str]], typer.Option("--remove", "-r", help="A tag to take off. Repeat for more.")] = None,
        as_json: Json = False):
    """Add tags to a part, so it can be found by them. Agents can't remove a tag the engineer set."""
    if not tags and not remove:
        raise typer.BadParameter("Give a tag to add, or one to --remove.")
    with connect() as client:
        row = tag_part(client, part, tags or [], remove or [])
    show_json(row) if as_json else typer.echo(clean(f"{row['code']}: {', '.join(row['tags']) or 'no tags'}"))


@app.command()
def activity(limit: Annotated[int, typer.Option(min=1, max=200)] = 20, as_json: Json = False):
    """Show recent changes and who made them."""
    with connect() as client:
        head = client.get("v1/changes?after=0&limit=1")["head"]
        events = client.get(f"v1/changes?after={max(0, head - limit)}&limit={limit}")["events"]
    rows = [{"at": e["at"], "command": e["command"]["type"], "by": e["actor"].get("name") or
             {"account": "engineer"}.get(e["actor"]["type"], e["actor"]["type"]), "via": e.get("via"),
             "source": e["command"].get("source"), "agent_ref": e["command"].get("agentRef"),
             "id": e["command"]["id"]} for e in reversed(events)]
    if as_json:
        show_json(rows)
    else:
        table(["WHEN (UTC)", "WHAT", "BY", "VIA", "SOURCE"],
              [[r["at"][:16].replace("T", " "), r["command"], r["by"], r["via"] or "", r["source"] or ""]
               for r in rows], "Nothing has happened yet.")


# Change

File = Annotated[Optional[str], typer.Option("--file", "-f", help="CSV with the parts to change. Use - for stdin.")]
PartRef = Annotated[Optional[str], typer.Option("--part", help="Part number or ID, to change a single part.")]
Quantity = Annotated[Optional[int], typer.Option("--quantity", "-q", min=0, max=999999,
                                                 help="Total needed. 0 removes the part.")]
SwapTo = Annotated[Optional[str], typer.Option(help="Replace the part with this one from the catalog.")]
Reference = Annotated[Optional[str], typer.Option(help="Where the need comes from, such as designators.")]
Complete = Annotated[bool, typer.Option("--complete", help="The file is the whole BOM. Remove parts it doesn't list.")]


def make_plan(data, project, file, part, quantity, swap_to, reference, complete):
    if bool(file) == bool(part):
        raise typer.BadParameter("Give either --file, or --part with --quantity.")
    name = data.projects[data.project(project)]
    if file:
        if quantity is not None or swap_to or reference is not None:
            raise typer.BadParameter("--quantity, --swap-to and --reference go with --part.")
        try:
            text = (sys.stdin.buffer if file == "-" else Path(file).open("rb")).read().decode("utf-8-sig")
        except (OSError, UnicodeDecodeError) as error:
            raise Problem(f"Can't read {file} as UTF-8 text: {error}", "invalid_file") from error
        changes = read_csv(text, name)
    else:
        if complete:
            raise typer.BadParameter("--complete goes with --file.")
        if quantity is None:
            raise typer.BadParameter("--part needs --quantity.")
        try:
            changes = [Change(part=part, quantity=quantity, swap_to=swap_to, reference=reference)]
        except ValueError as error:
            raise Problem(explain(error), "invalid_plan") from error
    return data.plan(name, changes, complete)


def describe(row):
    """One line a person can check. Shared by plans and pending proposals."""
    text = {"add": f"+ {row['code']}  {row['to']}", "remove": f"- {row['code']}  was {row['from']}",
            "change": f"~ {row['code']}  {row['from']} -> {row['to']}",
            "swap": f"~ {row.get('replaces')} -> {row['code']}  {row['from']} -> {row['to']}"}[row["action"]]
    notes = [row["name"]]
    if new := row.get("new_part"):
        details = [str(v) for k, v in new.items() if k not in ("name", "code", "price", "tags") and v]
        if cost := new.get("price"):
            details.append(f"{cost['amount']} {cost['currency']} each")
        names = [t["name"] if isinstance(t, dict) else t for t in new.get("tags") or []]
        notes.append("new part: " + ", ".join(details + [f"#{name}" for name in names]))
    if row.get("reference"):
        notes.append(f"ref {row['reference']}")
    if "to_buy_after" in row:
        notes.append(f"to buy {row['to_buy_before']} -> {row['to_buy_after']}")
        if row["free_stock"] and row["action"] != "remove":
            notes.append(f"{row['free_stock']} free in stock")
    if row.get("note"):
        notes.append(row["note"])
    if row.get("already_proposed"):
        notes.append("already proposed")
    if row.get("stale"):
        notes.append("OUT OF DATE, can't be applied")
    return clean(f"{text}  ({'; '.join(n for n in notes if n)})")


def show_plan(steps):
    changed = [s for s in steps if s["action"] != "none"]
    for step in changed:
        typer.echo(describe(step))
    same = len(steps) - len(changed)
    typer.echo(f"{len(changed)} to change, {same} already correct." if changed else "Nothing to change.")
    for note in gap_notes([{"part": s["code"], "missing": s["missing_print_details"]}
                           for s in changed if "missing_print_details" in s]):
        typer.echo(clean(f"note: {note}"))


@app.command()
def diff(project: Project, file: File = None, part: PartRef = None, quantity: Quantity = None, swap_to: SwapTo = None,
         reference: Reference = None, complete: Complete = False, as_json: Json = False):
    """Preview a change. Nothing is sent to the workspace."""
    steps = make_plan(workspace(), project, file, part, quantity, swap_to, reference, complete)
    show_json(public(steps)) if as_json else show_plan(steps)


@app.command()
def propose(project: Project, file: File = None, part: PartRef = None, quantity: Quantity = None,
            swap_to: SwapTo = None, reference: Reference = None, complete: Complete = False,
            source: Annotated[Optional[str], typer.Option(help="HTTPS link to the commit, drawing or datasheet.")] = None,
            agent_ref: Annotated[Optional[str], typer.Option(envvar="PARTRUN_AGENT_REF",
                                                             help="Your session or thread ID.")] = None,
            as_json: Json = False):
    """Send a change for the engineer to review. The BOM stays as it is until they apply it."""
    with connect() as client:
        steps = make_plan(Workspace.read(client), project, file, part, quantity, swap_to, reference, complete)
        submit(client, steps, source, agent_ref)
    if as_json:
        show_json(public(steps))
        return
    show_plan(steps)
    if sent := sum("proposal_id" in s for s in steps):
        typer.echo(f"Proposed {sent}. The engineer can review with: partrun apply")


@app.command()
def proposals(as_json: Json = False):
    """List proposals waiting for the engineer."""
    rows = workspace().pending()
    show_json(rows) if as_json else show_proposals(rows)


def show_proposals(rows):
    for project in dict.fromkeys(r["project"] for r in rows):
        typer.echo(clean(project))
        for row in rows:
            if row["project"] == project:
                typer.echo(f"  {row['id'][:8]}  {describe(row)}  by {clean(row['by'])}")
    if not rows:
        typer.echo("Nothing to review.")


def pick(rows, prefix, kind):
    matches = [r for r in rows if r["id"].startswith(prefix.lower())] if len(prefix) >= 4 else []
    if len(matches) != 1:
        raise Problem(f"{prefix} matches {len(matches) or 'no'} {kind}s. Use more of the ID." if matches or len(prefix) < 4
                      else f"No {kind} starts with {prefix}.", "record_missing")
    return matches[0]


def decide(ids, kind, verb, done):
    with connect() as client:
        data, origin = Workspace.read(client), client.origin
    rows = data.pending()
    if ids:
        rows = list({r["id"]: r for r in (pick(rows, i, "proposal") for i in ids)}.values())
    show_proposals(rows)
    if kind == "approve":
        rows = [r for r in rows if not r["stale"]]
    if not rows:
        return
    if not sys.stdin.isatty():
        raise Problem("Only the engineer can do this, in their own terminal.", "engineer_required")
    typer.confirm(f"{verb} {len(rows)}?", abort=True)
    failed = 0
    with engineer(origin, data.id) as client:
        for row in rows:
            try:
                client.command({"type": kind, "id": str(uuid4()), "proposalID": row["id"]})
            except Problem as problem:
                failed += 1
                typer.echo(f"  {row['id'][:8]}  {clean(row['code'])}: {problem}", err=True)
    typer.echo(f"{done} {len(rows) - failed} of {len(rows)}.")
    if failed:
        raise typer.Exit(1)


Ids = Annotated[Optional[list[str]], typer.Argument(metavar="[ID]...", help="Proposal IDs. Leave out for all of them.")]


@app.command()
def apply(ids: Ids = None):
    """Engineer only: review proposals and make them part of the BOM. Needs the recovery key."""
    decide(ids, "approve", "Apply", "Applied")


@app.command()
def reject(ids: Ids = None):
    """Engineer only: dismiss proposals. Needs the recovery key."""
    decide(ids, "reject", "Reject", "Rejected")


# Workstations and the agent relay, from the engineer's side

STATES = {
    "queued": "Queued. The workstation will pick it up when its relay is running.",
    "delivered": "The workstation has it.",
    "waiting": "Waiting for the current turn. The thread is open in another Codex window.",
    "sending": "Sending to the agent.",
    "running": "The agent is working.",
    "uncertain": "Checking delivery: the workstation couldn't confirm the agent got this.",
    "completed": "Done.",
    "failed": "Failed.",
    "interrupted": "Interrupted.",
    "cancelled": "Cancelled.",
}
ENDED = {"completed", "failed", "interrupted", "cancelled", "uncertain"}
ASKED = {"command": "run a command", "fileChange": "change files", "question": "ask a question",
         "permissions": "get wider permissions", "toolCall": "use a tool"}
ACTIVITY = {"command": "ran a command", "fileChange": "changed files", "webSearch": "searched the web",
            "toolCall": "used a tool", "plan": "updated its plan", "question": "asked a question",
            "permissions": "asked for permissions"}


def server_origin():
    try:
        saved = load_credentials()
    except Problem:
        saved = None
    return saved["server"] if saved else HOSTED


def say(event):
    """One relay event as a line of text, or None for events with nothing to show."""
    body = event["body"]
    if event["kind"] == "agent":
        return "\n".join(clean(line) for line in body["text"].splitlines())
    if event["kind"] == "activity":
        what = ACTIVITY.get(body["item"], "worked")
        files = f" ({body['files']})" if body.get("files") else ""
        if body["status"] == "declined":
            return f"· Declined: the agent wanted to {ASKED.get(body['item'], 'do something that needed approval')}."
        return f"· The agent {what}{files}." if body["status"] != "started" else None
    if event["kind"] == "request":
        until = body["expires"][11:16]
        if body["type"] == "question":
            lines = [f"? {clean(q['question'])}" + (" (" + " / ".join(clean(o["label"]) for o in q["options"]) + ")"
                                                   if q["options"] else "") for q in body["questions"]]
            return "\n".join(lines) + f"\n  Answer on the iPhone before {until}."
        if body["type"] == "command":
            return f"? The agent wants to run: {clean(body['command'])}\n  in {clean(body['folder'])}. " \
                   f"Allow once or decline on the iPhone before {until}."
        return f"? The agent wants to change: {', '.join(clean(f) for f in body['files']) or 'files'}. " \
               f"Allow once or decline on the iPhone before {until}."
    if event["kind"] == "resolution":
        return {"answered": "[Answered.]", "expired": "[Not answered in time. The agent was told no.]"}.get(body["state"])
    if event["kind"] == "status":
        reason = f" ({body['reason']})" if body.get("reason") and body["state"] in ("failed", "cancelled", "interrupted") else ""
        return f"[{STATES.get(body['state'], body['state'])}{reason}]"
    return None


def feed(client, after):
    while True:
        page = client.get(f"v1/relay?after={after}&limit=200")
        yield from page["events"]
        if len(page["events"]) < 200:
            return
        after = page["cursor"]


@app.command()
def hosts(pair: Annotated[bool, typer.Option("--pair", help="Print a code to pair a new workstation.")] = False,
          revoke: Annotated[Optional[str], typer.Option(metavar="ID", help="Revoke a workstation by ID.")] = None,
          as_json: Json = False):
    """Engineer only: list, pair or revoke the workstations that relay to an agent. Needs the recovery key."""
    with engineer(server_origin()) as client:
        if pair:
            code = client.call("POST", "v1/pairings")
            typer.echo(f"Pairing code {code['code']}, for one workstation within ten minutes. On it, run:\n"
                       f"  partrun bridge pair {code['code']}")
            return
        rows = client.get("v1/hosts")
        if revoke:
            chosen = pick(rows, revoke, "workstation")
            client.call("DELETE", f"v1/hosts/{chosen['id']}")
            typer.echo(f"Revoked {clean(chosen['name'])}. Its relay stops and its threads are unbound.")
            return
    if as_json:
        show_json(rows)
        return
    table(["ID", "NAME", "STATE", "LAST SEEN", "BOUND"],
          [[r["id"][:8], r["name"], "online" if r["online"] else "offline",
            (r["seen"] or "never")[:16].replace("T", " "),
            "; ".join(f"{b['project']}: {b['label']}" for b in r["bindings"]) or "-"] for r in rows],
          "No computers with messages on. Turn them on in the app under Settings → Computers.")


@app.command()
def ask(project: Project, text: Annotated[str, typer.Argument(help="The message for the agent.")],
        wait: Annotated[bool, typer.Option("--wait/--no-wait", help="Follow the reply until the turn ends.")] = True):
    """Engineer only: send a message to the agent thread bound to a project. Needs the recovery key."""
    with engineer(server_origin()) as client:
        project_id = Workspace.read(client).project(project)
        cursor = client.get("v1/relay")["cursor"]
        message = client.call("POST", "v1/messages", {"id": str(uuid4()), "projectID": project_id, "text": text},
                              retry=True)
        typer.echo(f"Sent {message['id'][:8]}. {STATES['queued']}")
        if not wait:
            return
        typer.echo("Following the reply. Ctrl-C stops following. The message stays queued.", err=True)
        try:
            while True:
                for event in feed(client, cursor):
                    cursor = event["seq"]
                    if event["messageID"] != message["id"] or event["kind"] == "message":
                        continue
                    if line := say(event):
                        typer.echo(line)
                    if event["kind"] == "status" and event["body"]["state"] in ENDED:
                        if event["body"]["state"] == "uncertain":
                            typer.echo(f"Check the thread in Codex, then: partrun thread {project} "
                                       f"--resend {message['id'][:8]} (or --cancel)")
                        return
                time.sleep(1)
        except KeyboardInterrupt:
            typer.echo(f"\nStopped following. See it later with: partrun thread {project}", err=True)


@app.command()
def thread(project: Project,
           resend: Annotated[Optional[str], typer.Option(metavar="ID", help="Send an uncertain message again.")] = None,
           cancel: Annotated[Optional[str], typer.Option(metavar="ID", help="Withdraw a message the agent hasn't started.")] = None,
           as_json: Json = False):
    """Engineer only: show the messages and replies in a project's agent thread. Needs the recovery key."""
    with engineer(server_origin()) as client:
        project_id = Workspace.read(client).project(project)
        rows = client.get(f"v1/messages?project={project_id}&limit=50")
        if resend or cancel:
            chosen = pick(rows, resend or cancel, "message")
            if resend:
                typer.echo("The workstation couldn't confirm the agent received this. Check the thread in Codex first:\n"
                           "if the agent already answered, sending it again repeats the work.")
                typer.confirm("Send it again?", abort=True)
            row = client.call("POST", f"v1/messages/{chosen['id']}/{'resend' if resend else 'cancel'}")
            typer.echo(f"{chosen['id'][:8]}: {STATES[row['state']]}")
            return
        ids = {r["id"] for r in rows}
        replies = {}
        for event in feed(client, 0):
            if event["messageID"] in ids and event["kind"] in ("agent", "activity", "request", "resolution"):
                replies.setdefault(event["messageID"], []).append(event)
    if as_json:
        show_json([{**r, "events": [{"kind": e["kind"], **e["body"]} for e in replies.get(r["id"], [])]} for r in rows])
        return
    if not rows:
        typer.echo("No messages yet. Send one with: partrun ask PROJECT \"text\"")
    for row in rows:
        typer.echo(f"{row['id'][:8]}  {row['created'][:16].replace('T', ' ')}  {STATES[row['state']]}")
        typer.echo(f"  You: {clean(row['text'])}")
        for event in replies.get(row["id"], []):
            if line := say(event):
                typer.echo("  " + line.replace("\n", "\n  "))


# Build plans

build_app = typer.Typer(no_args_is_help=True, help="A project's print and build plan: plates, print settings "
                        "and assembly steps. Quantities stay in the BOM.")
app.add_typer(build_app, name="build")
PlanFile = Annotated[str, typer.Argument(help="The plan as JSON, or - for standard input.", metavar="FILE")]


def read_plan(file):
    try:
        text = (sys.stdin.buffer if file == "-" else Path(file).open("rb")).read().decode("utf-8-sig")
        return json.loads(text)
    except (OSError, UnicodeDecodeError, ValueError) as error:
        raise Problem(f"Can't read {file} as JSON: {error}", "invalid_file") from error


def show_summary(summary):
    if "plates" in summary:
        trials = f", {summary['trial_plates']} of them trials" if summary["trial_plates"] else ""
        typer.echo(f"{summary['plates']} plates{trials}, {summary['print_specs']} print specs, "
                   f"{summary['steps']} steps. Production: {summary['grams']} g, {summary['minutes']} min.")
    for note in summary["notes"]:
        typer.echo(clean(f"note: {note}"))


@build_app.command("show")
def build_show(project: Project, as_json: Json = False):
    """Show the project's build plan and its revision."""
    data = workspace()
    build = data.build(project)
    if as_json:
        show_json(build)
        return
    if not build["revision"]:
        typer.echo("This project has no build plan yet. Write one with: partrun build set")
        return
    plan = build["plan"]
    typer.echo(clean(f"{build['project']}, revision {build['revision']}" + (f" by {build['author']}" if build["author"] else "")))
    for plate in plan["plates"]:
        parts = ", ".join(f"{i['quantity']} x {data.code_of(i['partID'])}"
                          for i in plate["items"])
        typer.echo(clean(f"  {'trial ' if plate['trial'] else ''}plate {plate['name']}: {plate['material']}"
                         f"{', ' + plate['nozzle'] + ' mm' if plate.get('nozzle') else ''}: {parts}"))
    for step in plan["steps"]:
        typer.echo(clean(f"  step {step['phase']}: {step['title']}"))
    show_summary(data.plan_summary(build["project_id"], plan))


@build_app.command("diff")
def build_diff(project: Project, file: PlanFile, as_json: Json = False):
    """Check a plan and resolve its part numbers. Nothing is sent."""
    data = workspace()
    resolved, summary = data.resolve_plan(project, read_plan(file))
    if as_json:
        show_json({"plan": resolved, **summary})
    else:
        show_summary(summary)


@build_app.command("set")
def build_set(project: Project, file: PlanFile,
              base_revision: Annotated[Optional[int], typer.Option(help="The revision you read. Fails if it has changed.")] = None,
              source: Annotated[Optional[str], typer.Option(help="HTTPS link to the commit the plan comes from.")] = None,
              agent_ref: Annotated[Optional[str], typer.Option(envvar="PARTRUN_AGENT_REF",
                                                               help="Your session or thread ID.")] = None,
              as_json: Json = False):
    """Replace the project's build plan. Parts can be named by part number, including proposed new parts."""
    with connect() as client:
        result = send_plan(client, project, read_plan(file), base_revision, agent_ref, source)
    if as_json:
        show_json(result)
    else:
        show_summary(result)
        typer.echo(clean(f"Saved {result['project']} build plan, revision {result['revision']}."))


# Models

model_app = typer.Typer(no_args_is_help=True, help="A project's 3D model for the phone: its meshes, welded and "
                        "compressed, and where each copy sits.")
app.add_typer(model_app, name="model")


def assembly_of(sources):
    """An assembly file, or STL files already in their assembled positions."""
    if len(sources) == 1 and sources[0].suffix.lower() == ".json":
        try:
            return json.loads(sources[0].read_text()), sources[0].parent
        except (OSError, ValueError) as error:
            raise Problem(f"Can't read {sources[0]} as JSON: {error}", "invalid_file") from error
    if not sources or any(p.suffix.lower() != ".stl" for p in sources):
        raise typer.BadParameter("Give one assembly JSON, or STL files in their assembled positions.")
    return {"instances": [{"mesh": str(p)} for p in sources]}, Path(".")


Sources = Annotated[list[Path], typer.Argument(help="An assembly JSON, or STL files in assembled positions.")]


@model_app.command("pack")
def model_pack(sources: Sources,
               out: Annotated[Path, typer.Option("--out", "-o", help="Where to write the bundle.")] = Path("model.prm"),
               as_json: Json = False):
    """Pack meshes into a bundle file. Nothing is sent."""
    data, summary = bundle.pack(*assembly_of(sources))
    out.write_bytes(data)
    show_json({**summary, "file": str(out)}) if as_json else typer.echo(
        f"{summary['meshes']} meshes, {summary['instances']} copies, {summary['triangles']} triangles, "
        f"{summary['bytes'] / 1e6:.2f} MB in {out}")


@model_app.command("push")
def model_push(project: Project, sources: Sources, as_json: Json = False):
    """Pack meshes, or read a packed bundle, and replace the project's model. The phone downloads it."""
    if len(sources) == 1 and sources[0].suffix.lower() == ".prm":
        data = sources[0].read_bytes()
        bundle.manifest(data)
    else:
        data, _ = bundle.pack(*assembly_of(sources))
    with connect() as client:
        key = Workspace.read(client).project(project)
        result = client.upload(f"v1/projects/{key}/model", data)
    show_json(result) if as_json else typer.echo(
        clean(f"Saved the model: {result['meshes']} meshes, {result['instances']} copies, {result['size'] / 1e6:.2f} MB."
              + (f" To make room, the server dropped its copy of: {', '.join(result['freed'])}. The phone keeps its own."
                 if result.get("freed") else "")))


@model_app.command("export")
def model_export(project: Project,
                 mesh: Annotated[Optional[str], typer.Argument(help="Which mesh. Leave out to list them.")] = None,
                 out: Annotated[Optional[Path], typer.Option("--out", "-o", help="Where to write the STL.")] = None,
                 as_json: Json = False):
    """Save one mesh of a project's model as STL, to compare a printed part with another design."""
    with connect() as client:
        key = Workspace.read(client).project(project)
        try:
            data = client.download(f"v1/projects/{key}/model")
        except Problem as error:
            if error.code == "record_missing":
                raise Problem("This project has no 3D model.", error.code) from error
            raise
    rows = bundle.meshes(data)
    if not mesh:
        return show_json(rows) if as_json else table(
            ["MESH", "SIZE (MM)", "PARTS"],
            [[r["mesh"], " x ".join(map(str, r["size_mm"])), ", ".join(r["parts"])] for r in rows], "No meshes.")
    result = bundle.stl(data, mesh)
    row = next(r for r in rows if r["mesh"].casefold() == mesh.casefold())
    # A mesh name comes from the workspace, so it never picks a folder.
    out = out or Path(re.sub(r"[^\w.-]+", "_", row["mesh"]).lstrip(".") + ".stl")
    if out.exists():
        raise Problem(f"{out} already exists. Choose another name with --out.", "file_exists")
    out.write_bytes(result)
    show_json({**row, "file": str(out)}) if as_json else typer.echo(clean(
        f"{row['mesh']}: {' x '.join(map(str, row['size_mm']))} mm, in {out}"))


@model_app.command("delete")
def model_delete(project: Project, as_json: Json = False):
    """Delete the server's copy of a project's model, to free space. Refused when no iPhone has saved it."""
    with connect() as client:
        result = delete_model(client, project)
    show_json(result) if as_json else typer.echo(clean(
        f"Deleted the server's copy of {result['project']}'s model and freed {result['freed'] / 1e6:.2f} MB. "
        "The iPhone keeps its own. To put it back, run: partrun model push" if result["freed"] else
        f"The server has no copy of {result['project']}'s model, so there was nothing to delete."))


@app.command()
def storage(as_json: Json = False):
    """Show the space 3D models take on the server, and which ones an iPhone has saved too."""
    with connect() as client:
        result = model_storage(client)
    if as_json:
        return show_json(result)
    typer.echo(f"{result['used'] / 1e6:.2f} of {result['limit'] / 1e6:.0f} MB used on the server.")
    table(["PROJECT", "ON SERVER", "ON IPHONE"],
          [[m["project"], f"{m['on_server'] / 1e6:.2f} MB" if m["on_server"] else "no",
            "yes" if m["saved_on_iphone"] else "no"] for m in result["models"]], "No 3D models yet.")


# The workstation's side

bridge_app = typer.Typer(no_args_is_help=True, help="Relay messages from the phone to an agent thread on this "
                         "workstation. Project files and command output stay here.")
app.add_typer(bridge_app, name="bridge")


def bridge_projects(config, name):
    with bridge.host_client(config) as client:
        rows = client.get("v1/bridge/projects")
    matches = [r for r in rows if r["id"] == name or r["name"].casefold() == name.strip().casefold()]
    if not matches:
        known = ", ".join(r["name"] for r in rows) or "none yet"
        raise Problem(f"No project named “{name}”. Projects: {known}.", "unknown_project")
    return matches[0]


@bridge_app.command("pair")
def bridge_pair(code: Annotated[str, typer.Argument(help="The code from: partrun hosts --pair")],
                server: Annotated[str, typer.Option(help="Your server, if you host your own.")] = HOSTED,
                name: Annotated[Optional[str], typer.Option(help="How this workstation appears on the phone.")] = None,
                yes: Annotated[bool, typer.Option("--yes", help="Skip the confirmation.")] = False):
    """Set up messages with their own code, on a computer that isn't connected with partrun login."""
    if bridge.load_config():
        raise Problem("This workstation is already paired. To start over, run: partrun bridge unpair", "already_paired")
    server = check_origin(server)
    name = (name or platform.node() or "workstation").strip()[:100]
    result = bridge.pair(server, code, name)
    config = {"server": server, "hostID": result["hostID"], "token": result["token"], "name": name,
              "checkouts": [], "bindings": {}}
    projects = ", ".join(clean(p) for p in result["projects"]) or "no projects yet"
    typer.echo(f"The code belongs to a workspace on {server} with: {projects}.")
    try:
        if not yes:
            if not sys.stdin.isatty():
                raise Problem("Confirm the pairing in a terminal, or pass --yes.", "confirm_required")
            typer.confirm(f"Pair this workstation as “{clean(name)}”?", abort=True)
        bridge.save_config(config)
    except BaseException:
        bridge.unpair(config)
        raise
    typer.echo(f"Paired as “{clean(name)}”. Next: partrun bridge allow PATH, then partrun bridge bind PROJECT")


@bridge_app.command("allow")
def bridge_allow(path: Annotated[Path, typer.Argument(help="A project checkout. Defaults to this folder.")] = Path("."),
                 remove: Annotated[bool, typer.Option("--remove", help="Take it off the list.")] = False):
    """Allow the relay to work in a project checkout, or stop allowing it."""
    config = bridge.require_config()
    try:
        checkout = bridge.canonical(path)
    except OSError as error:
        raise Problem(f"Can't open {path}: {error.strerror}", "invalid_path") from error
    if not Path(checkout).is_dir():
        raise Problem(f"{checkout} isn't a folder.", "invalid_path")
    if remove:
        config["checkouts"] = [c for c in config["checkouts"] if c != checkout]
        typer.echo(f"Removed {checkout}. Messages for threads bound to it will fail until it's allowed again.")
    elif checkout not in config["checkouts"]:
        config["checkouts"].append(checkout)
        typer.echo(f"Allowed {checkout}")
    bridge.save_config(config)


@bridge_app.command("threads")
def bridge_threads(path: Annotated[Path, typer.Argument(help="A project checkout. Defaults to this folder.")] = Path("."),
                   as_json: Json = False):
    """List the Codex threads saved for a checkout."""
    checkout = bridge.canonical(path)
    agent = Codex()
    try:
        rows = agent.threads(checkout)
    finally:
        agent.reset()
    if as_json:
        show_json(rows)
        return
    table(["THREAD", "UPDATED", "NAME"],
          [[r["id"], datetime.fromtimestamp(r["updated"]).strftime("%Y-%m-%d %H:%M") if r["updated"] else "",
            r["name"][:60]] for r in rows], f"No Codex threads for {checkout}.")


@bridge_app.command("bind")
def bridge_bind(project: Project,
                thread_id: Annotated[Optional[str], typer.Option("--thread", help="The Codex thread ID. "
                                     "Leave out to list this checkout's threads.")] = None,
                path: Annotated[Path, typer.Option("--checkout", help="The project checkout.")] = Path(".")):
    """Bind a project to one Codex thread in an allowed checkout. Messages for the project go to that thread."""
    config = bridge.require_config()
    checkout = bridge.canonical(path)
    if checkout not in config["checkouts"]:
        raise Problem(f"{checkout} isn't allowed yet. Run: partrun bridge allow {checkout}", "checkout_not_allowed")
    agent = Codex()
    try:
        threads = agent.threads(checkout)
        if not thread_id:
            bridge_threads(Path(checkout))
            raise Problem("Choose a thread and run this again with --thread ID.", "thread_required")
        matches = [t for t in threads if t["id"] == thread_id or (len(thread_id) >= 8 and t["id"].startswith(thread_id))]
        found = agent.thread(matches[0]["id"] if len(matches) == 1 else thread_id)
    except AgentError as error:
        raise Problem(f"Codex can't open that thread: {error}", "thread_missing") from error
    finally:
        agent.reset()
    if bridge.canonical_or_none(found["cwd"]) != checkout:
        raise Problem(f"That thread works in {found['cwd']}, not {checkout}.", "thread_mismatch")
    chosen = bridge_projects(config, project)
    label = f"{Path(checkout).name} · {found['name'][:60] or 'Codex thread'}"
    with bridge.host_client(config) as client:
        binding = client.call("POST", "v1/bridge/bindings", {"projectID": chosen["id"], "agent": "codex",
                                                              "threadID": found["id"], "label": label}, retry=True)
    config["bindings"] = {k: v for k, v in config["bindings"].items() if v.get("projectID") != chosen["id"]}
    config["bindings"][binding["id"]] = {"projectID": chosen["id"], "project": chosen["name"],
                                         "thread": found["id"], "checkout": checkout}
    bridge.save_config(config)
    typer.echo(f"{clean(chosen['name'])} → {clean(label)}. Start the relay with: partrun bridge run")


@bridge_app.command("unbind")
def bridge_unbind(project: Project):
    """Stop relaying a project's messages. Ones the agent hasn't started are cancelled."""
    config = bridge.require_config()
    chosen = bridge_projects(config, project)
    with bridge.host_client(config) as client:
        bound = [b for b in client.get("v1/bridge/inbox")["bindings"] if b["projectID"] == chosen["id"]]
        if not bound:
            raise Problem(f"{chosen['name']} isn't bound to this workstation.", "not_bound")
        client.call("DELETE", f"v1/bridge/bindings/{bound[0]['id']}")
    config["bindings"].pop(bound[0]["id"], None)
    bridge.save_config(config)
    typer.echo(f"Unbound {clean(chosen['name'])}.")


@bridge_app.command("status")
def bridge_status(as_json: Json = False):
    """Show this workstation's pairing, allowed checkouts and bound threads."""
    config = bridge.require_config()
    with bridge.host_client(config) as client:
        inbox = client.get("v1/bridge/inbox")
    data = {"server": config["server"], "name": inbox["name"], "checkouts": config["checkouts"],
            "bindings": [{**b, "checkout": config["bindings"].get(b["id"], {}).get("checkout")} for b in inbox["bindings"]],
            "open": len(inbox["messages"])}
    if as_json:
        show_json(data)
        return
    typer.echo(f"“{clean(data['name'])}” on {data['server']}")
    typer.echo("Allowed: " + (", ".join(data["checkouts"]) or "nothing yet (partrun bridge allow PATH)"))
    for b in data["bindings"]:
        typer.echo(f"  {clean(b['project'])} → {clean(b['label'])} in {b['checkout'] or 'a checkout not set up here'}")
    if not data["bindings"]:
        typer.echo("No projects bound yet (partrun bridge bind PROJECT).")
    typer.echo(f"{data['open']} message(s) open.")


@bridge_app.command("run")
def bridge_run():
    """Run the relay in the foreground. It takes each message to the bound thread and reports progress."""
    config = bridge.require_config()
    relay = bridge.open_relay(config)
    try:
        relay.run()
    except bridge.Revoked:
        typer.echo("Messages were turned off for this computer. Turn them on in the app under Settings → Computers, "
                   "then run this again.", err=True)
        raise typer.Exit(3) from None
    except KeyboardInterrupt:
        typer.echo("\nStopped. Messages wait on the server until the relay runs again.", err=True)
    finally:
        relay.agent.reset()


@bridge_app.command("unpair")
def bridge_unpair():
    """End this computer's access to messages, and delete its token and journal. It stays connected."""
    config = bridge.load_config()
    if not config:
        raise Problem("Messages aren't set up on this computer.", "not_paired")
    bridge.unpair(config)
    bridge.forget()
    typer.echo("Unpaired. This computer can't receive messages any more.")


# Agents

@app.command()
def mcp():
    """Run the MCP server over stdio. It can read, propose and create projects, and has no tool for applying."""
    try:
        from partrun.tools import server
    except ModuleNotFoundError as error:
        if error.name and error.name.split(".")[0] != "mcp":
            raise
        raise Problem("MCP support isn't installed. Run: pip install 'partrun[mcp]'\n"
                      "If you use pipx: pipx install --force 'partrun[mcp]'", "missing_extra") from error
    server.run()


class Target(str, Enum):
    claude = "claude"
    agents = "agents"


@app.command()
def skill(install: Annotated[Optional[list[Target]], typer.Option(
              help="claude for Claude Code, agents for Codex and others that read .agents/skills. Repeat for both.")] = None,
          here: Annotated[bool, typer.Option("--here", help="Install in this folder instead of for every project.")] = False):
    """Print the skill that teaches an agent to use PartRun, or install it."""
    text = files("partrun").joinpath("skill/SKILL.md").read_text(encoding="utf-8")
    if not install:
        typer.echo(text, nl=False)
        return
    for target in dict.fromkeys(install):
        path = (Path.cwd() if here else Path.home()) / f".{target.value}" / "skills" / "partrun" / "SKILL.md"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        typer.echo(f"Installed {path}")


def version(value: bool):
    if value:
        typer.echo(__version__)
        raise typer.Exit()


@app.callback()
def main(_: Annotated[bool, typer.Option("--version", callback=version, is_eager=True, help="Print the version.")] = False):
    pass
