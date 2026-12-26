"""One writer per workspace. Domain writes and their replay event share a transaction."""
import hashlib
import json
from datetime import datetime, timezone
from decimal import Decimal
from typing import Annotated, Literal
from uuid import UUID, uuid4, uuid5

from fastapi import HTTPException
from psycopg import sql
from psycopg.types.json import Jsonb
from pydantic import (BaseModel, ConfigDict, Field, HttpUrl, StringConstraints, TypeAdapter, field_validator,
                      model_validator)

LineIDs = Annotated[list[UUID], Field(min_length=1, max_length=128)]
PartID = Annotated[str, Field(min_length=1, max_length=64)]
Count = Annotated[str, Field(pattern=r"^[1-9][0-9]{0,11}$")]
Revision = Annotated[int, Field(strict=True, ge=1, le=2147483647)]


# Money as written, so no float ever rounds it.
Amount = Annotated[str, Field(pattern=r"^(0|[1-9][0-9]{0,11})(\.[0-9]{1,4})?$")]
Currency = Annotated[str, Field(pattern=r"^[A-Z]{3}$")]
Tag = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=40, pattern=r"^[^,\r\n]+$")]
TAG_LIMIT = 20


class Command(BaseModel):
    model_config = ConfigDict(extra="forbid")
    id: UUID
    source: HttpUrl | None = None

    @field_validator("source")
    @classmethod
    def public_reference(cls, value):
        if value and (value.scheme != "https" or value.username or value.password
                      or value.query or len(str(value)) > 512):
            raise ValueError("expected a stable HTTPS reference")
        return value


AgentRef = Annotated[str, Field(pattern=r"^[a-zA-Z0-9_.:-]{1,96}$")]
Name = Annotated[str, Field(min_length=1, max_length=100, pattern=r"\S")]
Reference = Annotated[str, Field(max_length=240)]


class Propose(Command):
    type: Literal["propose"]
    lineID: UUID
    baseRevision: Revision
    partID: PartID
    quantity: Count | Literal["0"]
    # Claimed provenance, never an authenticated identity or approval.
    agentRef: AgentRef | None = None
    # Left out, the line keeps its reference.
    reference: Reference | None = None


class Approve(Command):
    type: Literal["approve"]
    proposalID: UUID


class Reject(Command):
    type: Literal["reject"]
    proposalID: UUID


class Order(Command):
    type: Literal["order"]
    lineID: UUID
    baseRevision: Revision
    quantity: Count


class Cancel(Command):
    type: Literal["cancel"]
    orderID: UUID


class Paid(BaseModel):
    """What a whole receipt cost. Never required."""
    paid: Amount | None = None
    currency: Currency | None = None

    @model_validator(mode="after")
    def paid_in_something(self):
        if (self.paid is None) != (self.currency is None):
            raise ValueError("paid and currency go together")
        return self


class Receive(Command, Paid):
    type: Literal["receive"]
    partID: PartID
    quantity: Count
    orderID: UUID | None = None
    lineID: UUID | None = None
    lineIDs: LineIDs | None = None
    stockOnly: Literal[True] | None = None


class Allocate(Command):
    type: Literal["allocate"]
    receiptID: UUID
    lineID: UUID
    baseRevision: Revision
    quantity: Count


class UseStock(Command):
    """Reserves free stock, oldest first, for the lines of a part still to buy.
    Limited to lineIDs when given. Nothing free or nothing short is a no-op, so a
    tap queued offline never fails after someone else used the stock."""
    type: Literal["useStock"]
    partID: PartID
    lineIDs: LineIDs | None = None


class Borrow(Command):
    """Moves reserved stock from one project's line to another line of the same part.
    Moves at most what the receiving line still needs and what the other line holds,
    so a tap queued offline never fails after someone else moved the stock."""
    type: Literal["borrow"]
    lineID: UUID
    fromLineID: UUID
    quantity: Count


class Install(Command):
    """Builds in stock a line has reserved. It stays the line's, and leaves what is on hand.
    Takes at most what is reserved, so a tap queued offline never fails."""
    type: Literal["install"]
    lineID: UUID
    quantity: Count


class Uninstall(Command):
    """Takes installed pieces back out. They are on hand again, still reserved for the line."""
    type: Literal["uninstall"]
    lineID: UUID
    quantity: Count


class Project(Command):
    type: Literal["project"]
    name: Name


class RenameProject(Command):
    type: Literal["renameProject"]
    projectID: UUID
    name: Name


class DeleteProject(Command):
    """Ends a project. Its purchases stay, as free stock."""
    type: Literal["deleteProject"]
    projectID: UUID


Latitude = Annotated[float, Field(ge=-90, le=90, allow_inf_nan=False)]
Longitude = Annotated[float, Field(ge=-180, le=180, allow_inf_nan=False)]


class SaveShop(Command):
    """Creates a saved shop, or replaces its details. Coordinates come as a pair."""
    type: Literal["saveShop"]
    shopID: UUID
    name: Name
    address: Annotated[str, Field(max_length=300)] = ""
    latitude: Latitude | None = None
    longitude: Longitude | None = None
    note: Annotated[str, Field(max_length=500)] = ""

    @model_validator(mode="after")
    def both_coordinates(self):
        if (self.latitude is None) != (self.longitude is None):
            raise ValueError("latitude and longitude go together")
        return self


class DeleteShop(Command):
    """Removes a saved shop and its stop. Past purchases are unaffected."""
    type: Literal["deleteShop"]
    shopID: UUID


class Stop(BaseModel):
    model_config = ConfigDict(extra="forbid")
    shopID: UUID
    partIDs: Annotated[list[PartID], Field(max_length=200)] = []
    visited: bool = False


class PlanRun(Command):
    """Replaces the run: its stops in order, the parts to get at each, and which are done."""
    type: Literal["planRun"]
    stops: Annotated[list[Stop], Field(max_length=20)]


class Price(BaseModel):
    """An estimate for one piece. The server adds when it was given and who gave it."""
    model_config = ConfigDict(extra="forbid")
    amount: Amount
    currency: Currency
    # A shop's product page, which often needs its query string.
    url: Annotated[str, Field(max_length=1000)] | None = None

    @field_validator("url")
    @classmethod
    def web_page(cls, value):
        if value is not None:
            page = WEB.validate_python(value)
            if page.scheme != "https" or page.username or page.password:
                raise ValueError("expected an HTTPS page")
        return value


WEB = TypeAdapter(HttpUrl)


class CatalogPart(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    name: Name
    code: Name
    spec: Reference = ""
    # A printed part is made, not bought: its line is printed, and a printed copy is a receipt.
    category: Literal["mechanical", "electronic", "printed"]
    manufacturer: Name | None = None
    material: Name | None = None
    dimensions: Name | None = None
    package: Name | None = None
    value: Name | None = None
    price: Price | None = None
    tags: Annotated[list[Tag], Field(max_length=TAG_LIMIT)] | None = None

    def details(self):
        return self.model_dump(exclude={"name", "code", "spec", "price", "tags"}, exclude_none=True)


class AddStock(Command, Paid):
    """Puts a part no project has asked for on the shelf. A part the catalog already has gets the stock."""
    type: Literal["addStock"]
    part: CatalogPart
    quantity: Count


class SetPrice(Command):
    """Replaces a part's estimate, or clears it when price is left out."""
    type: Literal["setPrice"]
    partID: PartID
    price: Price | None = None


class SetPaid(Command, Paid):
    """Records, corrects or clears what a receipt cost."""
    type: Literal["setPaid"]
    receiptID: UUID


class TagPart(Command):
    """Adds and removes tags. One that is already there, or already gone, is a no-op."""
    type: Literal["tagPart"]
    partID: PartID
    add: Annotated[list[Tag], Field(max_length=TAG_LIMIT)] = []
    remove: Annotated[list[Tag], Field(max_length=TAG_LIMIT)] = []


class AddLine(Command):
    type: Literal["addLine"]
    projectID: UUID
    partID: PartID | None = None
    part: CatalogPart | None = None
    quantity: Count
    reference: Reference = ""
    # Reserve free stock for the new line in the same transaction.
    useStock: Literal[True] | None = None


class ProposeLine(AddLine):
    type: Literal["proposeLine"]
    agentRef: AgentRef | None = None
    # Approval reserves free stock. Agents never reserve it themselves.
    useStock: None = None


class EditLine(Command):
    type: Literal["editLine"]
    partID: PartID | None = None
    lineID: UUID
    baseRevision: Revision
    quantity: Count | Literal["0"]
    reference: Reference


class Reverse(Command):
    type: Literal["reverse"]
    receiptID: UUID
    reason: Name


Key = Annotated[str, Field(pattern=r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$")]
Text = Annotated[str, Field(max_length=2000)]
# Millimetres, such as 0.4 or 0.6.
Nozzle = Annotated[str, Field(pattern=r"^(0\.[1-9][0-9]?|[1-2](\.[0-9]{1,2})?)$")]
# Slicer settings to keep, such as {"walls": "2", "infill": "15%"}. Shown as written.
Settings = Annotated[dict[Annotated[str, Field(min_length=1, max_length=40, pattern=r"\S")],
                          Annotated[str, Field(min_length=1, max_length=100)]], Field(max_length=30)]
Measure = Annotated[float, Field(ge=0, le=1e6, allow_inf_nan=False)]


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class PlateItem(Strict):
    partID: PartID
    quantity: Annotated[int, Field(strict=True, ge=1, le=999)]


class Plate(Strict):
    """One print job: a set of parts sliced together with one material and nozzle."""
    id: Key
    name: Name
    material: Name
    nozzle: Nozzle | None = None
    printer: Name | None = None
    settings: Settings = {}
    grams: Measure | None = None
    minutes: Measure | None = None
    # A fit test to print and check before the production plates.
    trial: bool = False
    notes: Text = ""
    items: Annotated[list[PlateItem], Field(min_length=1, max_length=200)]


class PrintSpec(Strict):
    """What one printed part needs beyond its plate's defaults."""
    partID: PartID
    material: Name | None = None
    nozzle: Nozzle | None = None
    settings: Settings = {}
    notes: Text = ""
    # The mesh's name in the project's model bundle.
    mesh: Key | None = None


class Step(Strict):
    id: Key
    phase: Name
    title: Annotated[str, Field(min_length=1, max_length=200, pattern=r"\S")]
    detail: Text = ""
    # Printed and bought parts the step uses, to show and to check on hand.
    parts: Annotated[list[PartID], Field(max_length=100)] = []
    view: Literal["assembled", "exploded", "internals"] = "assembled"


class Plan(Strict):
    notes: Text = ""
    plates: Annotated[list[Plate], Field(max_length=100)] = []
    parts: Annotated[list[PrintSpec], Field(max_length=500)] = []
    steps: Annotated[list[Step], Field(max_length=500)] = []

    @model_validator(mode="after")
    def unique_keys(self):
        for kind, keys in (("plate", [p.id for p in self.plates]), ("print spec", [p.partID for p in self.parts]),
                           ("step", [s.id for s in self.steps])):
            if len(set(keys)) != len(keys):
                raise ValueError(f"duplicate {kind}")
        for plate in self.plates:
            if len({i.partID for i in plate.items}) != len(plate.items):
                raise ValueError("duplicate plate item")
        return self

    def part_ids(self):
        return ({i.partID for p in self.plates for i in p.items} | {p.partID for p in self.parts}
                | {part for s in self.steps for part in s.parts})


class SetBuildPlan(Command):
    """Replaces a project's build plan. baseRevision 0 creates the first one."""
    type: Literal["setBuildPlan"]
    projectID: UUID
    baseRevision: Annotated[int, Field(strict=True, ge=0, le=2147483647)]
    plan: Plan
    agentRef: AgentRef | None = None


class MarkStep(Command):
    """Ticks a build step or notes it. Left out, done or note keeps its value.
    A step the plan no longer has keeps its progress, so a tap queued offline never fails."""
    type: Literal["markStep"]
    projectID: UUID
    step: Key
    done: bool | None = None
    note: Annotated[str, Field(max_length=500)] | None = None


Commands = Annotated[Propose | Approve | Order | Cancel | Receive | Allocate |
                     Project | AddLine | EditLine | Reverse | ProposeLine | Reject |
                     RenameProject | DeleteProject | SaveShop | DeleteShop | PlanRun | UseStock | Borrow |
                     Install | Uninstall |
                     SetBuildPlan | MarkStep | AddStock | SetPrice | SetPaid | TagPart,
                     Field(discriminator="type")]
# Everything else changes approved demand or stock, or undoes work, which is the engineer's decision.
# A new project is empty, so it buys and reserves nothing.
# A build plan describes how to print and assemble; quantities still come through proposals.
# Estimates and tags describe a part. Neither buys nor reserves anything.
AGENT_COMMANDS = (Project, Propose, ProposeLine, SetBuildPlan, SetPrice, TagPart)
# What this server can do beyond the first release, so a newer app knows what to offer.
FEATURES = ["prices", "tags", "recovery", "storage"]
TABLES = ("projects", "demand", "proposals", "purchase_orders", "receipts",
          "stock_movements", "allocations", "receipt_reversals", "shops", "runs",
          "build_plans", "build_progress")


def wire(row):
    result = {}
    for key, value in row.items():
        if key == "account_id":
            continue
        if isinstance(value, Decimal):
            value = format(value.normalize(), "f")
        elif isinstance(value, datetime):
            value = value.isoformat()
        elif isinstance(value, UUID):
            value = str(value)
        result[key] = value
    return result


class Ledger:
    def __init__(self, db, owner, agent=None, via=None):
        self.db = db
        self.owner = owner
        self.agent = agent
        self.via = via
        self.changed = {}

    @property
    def author(self):
        return self.agent["name"] if self.agent else None

    def rows(self, query, *args):
        return self.db.execute(query, (self.owner, *args)).fetchall()

    def one(self, table, key):
        query = sql.SQL("SELECT * FROM {} WHERE account_id=%s AND id=%s").format(sql.Identifier(table))
        rows = self.rows(query, key)
        if not rows:
            raise HTTPException(404, "record_missing")
        return rows[0]

    def write(self, table, key, *, update=False, **fields):
        names = list(map(sql.Identifier, fields))
        if update:
            query = sql.SQL("UPDATE {} SET {} WHERE account_id=%s AND id=%s RETURNING *").format(
                sql.Identifier(table), sql.SQL(",").join(sql.SQL("{}=%s").format(n) for n in names))
            args = (*fields.values(), self.owner, key)
        else:
            query = sql.SQL("INSERT INTO {} (account_id,id,{}) VALUES (%s,%s,{}) RETURNING *").format(
                sql.Identifier(table), sql.SQL(",").join(names),
                sql.SQL(",").join(sql.Placeholder() for _ in fields))
            args = (self.owner, key, *fields.values())
        row = self.db.execute(query, args).fetchone()
        item = wire(row)
        if table == "parts":
            item["unit"] = "each"
        self.changed.setdefault(table, []).append(item)

    def bootstrap(self):
        self.db.execute("INSERT INTO ledger_workspaces(account_id) VALUES (%s)", (self.owner,))
        projects = {}
        for row in self.rows("SELECT * FROM requirements WHERE account_id=%s ORDER BY project, part_id"):
            name = row["project"]
            if name not in projects:
                projects[name] = uuid4()
                self.write("projects", projects[name], name=name)
            self.write("demand", uuid4(), project_id=projects[name], part_id=row["part_id"],
                       quantity=row["quantity"], revision=1)
        # Cursor zero is the initial snapshot.
        self.import_purchases()

    def import_purchases(self):
        """Receive prototype purchases the ledger has not seen. Their IDs stay valid for retries."""
        for row in self.rows("""SELECT * FROM purchases p WHERE account_id=%s AND NOT EXISTS
                (SELECT 1 FROM ledger_events e WHERE e.account_id=p.account_id AND e.command_id=p.id)
                ORDER BY created_at,id"""):
            self.execute(Receive(id=row["id"], type="receive", partID=row["part_id"],
                                 quantity=str(row["quantity"])), migrated_at=row["created_at"])

    def execute(self, command, migrated_at=None):
        # Take the lock before checking the command or available stock. Under READ
        # COMMITTED each following statement sees the preceding writer's commit.
        cursor = self.rows("SELECT cursor FROM ledger_workspaces WHERE account_id=%s FOR UPDATE")[0]["cursor"]
        payload = command.model_dump(mode="json", exclude_none=True)
        fingerprint = hashlib.sha256(json.dumps(payload, sort_keys=True).encode()).digest()
        prior = self.rows("SELECT payload_hash,event FROM ledger_events WHERE account_id=%s AND command_id=%s",
                          command.id)
        if prior:
            if prior[0]["payload_hash"] != fingerprint:
                raise HTTPException(409, "command_id_reused")
            return prior[0]["event"]
        self.changed = {}
        when = migrated_at or datetime.now(timezone.utc)
        self.apply(command, when)
        event = {"version": 1, "cursor": cursor + 1, "command": payload,
                 "actor": {"type": "migration" if migrated_at else "account", "id": str(self.owner)},
                 "at": when.isoformat(), "upserts": self.changed}
        if self.agent:
            event["actor"] = {"type": "agent", "id": str(self.agent["id"]), "name": self.agent["name"]}
        if self.via:
            event["via"] = self.via
        self.db.execute("UPDATE ledger_workspaces SET cursor=cursor+1 WHERE account_id=%s", (self.owner,))
        self.db.execute("INSERT INTO ledger_events VALUES (%s,%s,%s,%s,%s)",
                        (self.owner, cursor + 1, command.id, fingerprint, Jsonb(event)))
        return event

    def live_project(self, project_id):
        project = self.one("projects", project_id)
        if project["deleted_at"]:
            raise HTTPException(409, "project_deleted")
        return project

    def checked_line(self, line_id, expected):
        line = self.one("line_balances", line_id)
        self.live_project(line["project_id"])
        if line["revision"] != expected:
            raise HTTPException(409, {"code": "stale_revision", "current": line["revision"]})
        return line

    def revise(self, line, part_id, quantity, **fields):
        # Release reservations that no longer fit, retaining the original receipt.
        # Installed pieces are in the build whatever the BOM says, so they stay used up.
        capacity = 0
        if line["part_id"] == part_id:
            capacity = max(0, quantity - self.one("line_installed", line["id"])["installed"])
        for allocation in self.rows("""SELECT * FROM allocations
                WHERE account_id=%s AND line_id=%s AND quantity>0 ORDER BY id""", line["id"]):
            fits = min(capacity, allocation["quantity"] - allocation["installed"])
            keep = allocation["installed"] + fits
            if keep < allocation["quantity"]:
                self.write("allocations", allocation["id"], update=True, quantity=keep)
                # A part swap strands what was bought. A smaller quantity just frees it.
                if line["part_id"] != part_id:
                    self.write("receipts", allocation["receipt_id"], update=True, review=True)
            capacity -= fits
        self.write("demand", line["id"], update=True, revision=line["revision"] + 1,
                   part_id=part_id, quantity=quantity, **fields)

    def check_new_line(self, cmd):
        self.live_project(cmd.projectID)
        if (cmd.part is None) == (cmd.partID is None):
            raise HTTPException(422, "choose_one_part")
        if cmd.partID:
            self.one("parts", cmd.partID)
            if self.rows("""SELECT 1 FROM demand WHERE account_id=%s AND project_id=%s
                            AND part_id=%s AND quantity>0""", cmd.projectID, cmd.partID):
                raise HTTPException(409, "already_required")

    def catalog_match(self, part):
        """The one catalog part a proposed new part already is, or None. The number must match and no known detail
        may differ, as in the CLI's planner. Printed parts must share a name too: projects reuse numbers like Body."""
        def same(known):
            wanted = {k: v for k, v in part.items() if k not in ("code", "name", "spec", "price", "tags")}
            if wanted["category"] == "printed" and known["name"].casefold() != part["name"].casefold():
                return False
            return not any(known["metadata"].get(k) and known["metadata"][k].casefold() != v.casefold()
                           for k, v in wanted.items())
        found = [p["id"] for p in self.rows("SELECT * FROM parts WHERE account_id=%s AND lower(code)=lower(%s)",
                                            part["code"]) if same(p)]
        return found[0] if len(found) == 1 else None

    def share_new_part(self, part_id, code):
        """Other open proposals for the part just created use it, so approving them can't create it again."""
        for proposal in self.rows("""SELECT id, part FROM proposals WHERE account_id=%s AND part_id IS NULL
                AND approved_by IS NULL AND rejected_by IS NULL AND id::text<>%s
                AND lower(part->>'code')=lower(%s) ORDER BY id""", part_id, code):
            if self.catalog_match(proposal["part"]) != part_id:
                continue
            self.write("proposals", proposal["id"], update=True, part_id=part_id, part=None)
            # Saved build plans named the part by its proposal.
            old, new = json.dumps(str(proposal["id"])), json.dumps(part_id)
            for build in self.rows("""SELECT * FROM build_plans WHERE account_id=%s
                    AND strpos(plan::text,%s)>0 ORDER BY id""", old):
                self.write("build_plans", build["id"], update=True, revision=build["revision"] + 1,
                           plan=Jsonb(json.loads(json.dumps(build["plan"]).replace(old, new))))

    def stamped(self, price, when):
        """A price as it is kept: with the time it was given and who gave it."""
        return price and {**price.model_dump(exclude_none=True), "at": when.isoformat(), "by": self.author}

    def new_part(self, part_id, part, price, tags):
        self.write("parts", part_id, name=part.name, code=part.code, spec=part.spec, metadata=Jsonb(part.details()),
                   tags=Jsonb(self.with_tags([], tags)), price=price and Jsonb(price))
        self.share_new_part(part_id, part.code)

    def with_tags(self, current, add):
        """The tags with these added, each {"name", "by"}. A tag another part has keeps that spelling."""
        result = list(current)
        for tag in add:
            if any(t["name"].casefold() == tag["name"].casefold() for t in result):
                continue
            known = self.rows("""SELECT t->>'name' AS name FROM parts, jsonb_array_elements(tags) t
                WHERE account_id=%s AND lower(t->>'name')=lower(%s) ORDER BY 1 LIMIT 1""", tag["name"])
            result.append({**tag, "name": known[0]["name"] if known else tag["name"]})
        if len(result) > TAG_LIMIT:
            raise HTTPException(422, "too_many_tags")
        return result

    def tag_part(self, cmd):
        current = self.one("parts", cmd.partID)["tags"]
        gone = {name.casefold() for name in cmd.remove}
        if self.agent and any(t["by"] is None and t["name"].casefold() in gone for t in current):
            raise HTTPException(409, "engineer_tag")
        tags = self.with_tags([t for t in current if t["name"].casefold() not in gone],
                              [{"name": name, "by": self.author} for name in cmd.add])
        if tags != current:
            self.write("parts", cmd.partID, update=True, tags=Jsonb(tags))

    def add_stock(self, cmd, when):
        part_id = self.catalog_match(cmd.part.model_dump(exclude_none=True))
        if part_id is None:
            part_id = str(cmd.id)
            self.new_part(part_id, cmd.part, self.stamped(cmd.part.price, when),
                          [{"name": name, "by": self.author} for name in cmd.part.tags or []])
        self.receive(Receive(id=cmd.id, type="receive", partID=part_id, quantity=cmd.quantity, stockOnly=True,
                             paid=cmd.paid, currency=cmd.currency), when)

    def add_line(self, cmd, when, price=None, tags=None):
        """price and tags are a proposal's, already carrying their author."""
        self.check_new_line(cmd)
        if cmd.part:
            part_id = str(cmd.id)
            self.new_part(part_id, cmd.part, price or self.stamped(cmd.part.price, when),
                          tags or [{"name": name, "by": self.author} for name in cmd.part.tags or []])
        else:
            part_id = cmd.partID
        self.write("demand", cmd.id, project_id=cmd.projectID, part_id=part_id,
                   quantity=Decimal(cmd.quantity), revision=1, reference=cmd.reference)
        if cmd.useStock:
            self.reserve_free(part_id, [cmd.id])

    def open_proposal(self, key):
        proposal = self.one("proposals", key)
        if proposal["approved_by"] or proposal["rejected_by"]:
            raise HTTPException(409, "proposal_closed")
        return proposal

    def approve(self, cmd, when):
        proposal = self.open_proposal(cmd.proposalID)
        reference = proposal["reference"]
        if proposal["line_id"]:
            line = self.checked_line(proposal["line_id"], proposal["base_revision"])
            self.revise(line, proposal["part_id"], proposal["quantity"],
                        **({} if reference is None else {"reference": reference}))
        else:
            # The new line keeps the proposal's ID, and so does a new part. Its price and tags are the agent's.
            part = dict(proposal["part"] or {})
            price, tags = part.pop("price", None), part.pop("tags", None)
            self.add_line(AddLine(type="addLine", id=proposal["id"], projectID=proposal["project_id"],
                                  partID=proposal["part_id"], part=part or None,
                                  quantity=str(int(proposal["quantity"])), reference=reference or ""),
                          when, price, tags)
        # Approved demand takes free stock before anything goes on the shopping list.
        self.reserve_free(proposal["part_id"] or str(proposal["id"]), [proposal["line_id"] or proposal["id"]])
        self.write("proposals", cmd.proposalID, update=True, approved_by=self.owner)

    def delete_project(self, project_id, when):
        self.live_project(project_id)
        # Zero each line through the same path as an edit, so its allocations return to free stock.
        for line in self.rows("""SELECT * FROM line_balances WHERE account_id=%s AND project_id=%s
                                 AND quantity>0 ORDER BY id""", project_id):
            self.revise(line, line["part_id"], Decimal(0))
        for order in self.rows("""SELECT o.id FROM order_balances o JOIN demand d
                ON d.account_id=o.account_id AND d.id=o.line_id
                WHERE o.account_id=%s AND d.project_id=%s AND o.remaining>0 ORDER BY o.id""", project_id):
            self.write("purchase_orders", order["id"], update=True, cancelled=True)
        for proposal in self.rows("""SELECT p.id FROM proposals p LEFT JOIN demand d
                ON d.account_id=p.account_id AND d.id=p.line_id
                WHERE p.account_id=%s AND %s IN (p.project_id, d.project_id)
                AND p.approved_by IS NULL AND p.rejected_by IS NULL ORDER BY p.id""", project_id):
            self.write("proposals", proposal["id"], update=True, rejected_by=self.owner)
        self.write("projects", project_id, update=True, deleted_at=when)

    def run_stops(self):
        rows = self.rows("SELECT stops FROM runs WHERE account_id=%s AND id=%s", self.owner)
        return rows[0]["stops"] if rows else []

    def plan_run(self, cmd):
        shops = [stop.shopID for stop in cmd.stops]
        parts = [part for stop in cmd.stops for part in stop.partIDs]
        if len(set(shops)) != len(shops):
            raise HTTPException(422, "duplicate_stop")
        if len(set(parts)) != len(parts):
            # A part is bought at one stop, so the checklists never double count.
            raise HTTPException(422, "part_in_two_stops")
        if shops:
            live = {r["id"] for r in self.rows(
                "SELECT id FROM shops WHERE account_id=%s AND id=ANY(%s) AND deleted_at IS NULL", shops)}
            if live != set(shops):
                raise HTTPException(409, "shop_missing")
        if parts:
            known = {r["id"] for r in self.rows("SELECT id FROM parts WHERE account_id=%s AND id=ANY(%s)", parts)}
            if known != set(parts):
                raise HTTPException(404, "record_missing")
        stops = [stop.model_dump(mode="json") for stop in cmd.stops]
        exists = self.rows("SELECT 1 FROM runs WHERE account_id=%s AND id=%s", self.owner)
        self.write("runs", self.owner, update=bool(exists), stops=Jsonb(stops))

    def use_stock(self, cmd):
        self.one("parts", cmd.partID)
        if cmd.lineIDs and len(set(cmd.lineIDs)) != len(cmd.lineIDs):
            raise HTTPException(422, "invalid_scope")
        self.reserve_free(cmd.partID, cmd.lineIDs)

    def borrow(self, cmd):
        if cmd.lineID == cmd.fromLineID:
            raise HTTPException(422, "same_line")
        target, source = self.one("line_balances", cmd.lineID), self.one("line_balances", cmd.fromLineID)
        self.live_project(target["project_id"])
        self.live_project(source["project_id"])
        if target["part_id"] != source["part_id"]:
            raise HTTPException(409, "part_mismatch")
        left = min(Decimal(cmd.quantity), target["to_buy"], source["reserved"])
        # A fixed order, so a replayed command moves the same reservations.
        for allocation in self.rows("""SELECT * FROM allocations WHERE account_id=%s AND line_id=%s
                AND quantity>installed ORDER BY id DESC""", cmd.fromLineID):
            if not left:
                break
            take = min(left, allocation["quantity"] - allocation["installed"])
            self.write("allocations", allocation["id"], update=True, quantity=allocation["quantity"] - take)
            self.write("allocations", uuid4(), line_id=cmd.lineID, receipt_id=allocation["receipt_id"], quantity=take)
            left -= take

    def move_installed(self, cmd):
        line = self.one("line_balances", cmd.lineID)
        self.live_project(line["project_id"])
        left, installing = Decimal(cmd.quantity), isinstance(cmd, Install)
        # Only pieces of the line's current part: a swapped line can still hold installed ones of the old part.
        for allocation in self.rows("""SELECT a.* FROM allocations a
                JOIN receipts r ON r.account_id=a.account_id AND r.id=a.receipt_id
                WHERE a.account_id=%s AND a.line_id=%s AND r.part_id=%s ORDER BY a.id""", line["id"], line["part_id"]):
            installed = allocation["installed"]
            take = min(left, allocation["quantity"] - installed if installing else installed)
            if take:
                self.write("allocations", allocation["id"], update=True,
                           installed=installed + take if installing else installed - take)
                left -= take

    def reserve_free(self, part_id, line_ids=None):
        # Lots held for review wait for an explicit allocation from the part's stock screen.
        lots = self.rows("""SELECT t.id, t.quantity - COALESCE((SELECT sum(a.quantity) FROM allocations a
                WHERE a.account_id=t.account_id AND a.receipt_id=t.id),0) AS free
            FROM active_receipts t WHERE t.account_id=%s AND t.part_id=%s AND NOT t.review
            ORDER BY t.created_at,t.id""", part_id)
        lots = [[lot["id"], lot["free"]] for lot in lots if lot["free"] > 0]
        lines = self.rows("""SELECT l.id,l.to_buy FROM line_balances l JOIN projects p
            ON p.account_id=l.account_id AND p.id=l.project_id AND p.deleted_at IS NULL
            WHERE l.account_id=%s AND l.part_id=%s AND l.to_buy>0 ORDER BY p.name,l.id""", part_id)
        for line in lines:
            if line_ids and line["id"] not in line_ids:
                continue
            short = line["to_buy"]
            for lot in lots:
                take = min(short, lot[1])
                if not take:
                    continue
                self.write("allocations", uuid4(), line_id=line["id"], receipt_id=lot[0], quantity=take)
                lot[1] -= take
                short -= take
                if not short:
                    break

    def set_build_plan(self, cmd):
        self.live_project(cmd.projectID)
        current = self.rows("SELECT revision FROM build_plans WHERE account_id=%s AND id=%s", cmd.projectID)
        revision = current[0]["revision"] if current else 0
        if revision != cmd.baseRevision:
            raise HTTPException(409, {"code": "stale_revision", "current": revision})
        # A part not approved yet goes by its proposal's ID, which approval gives the new part.
        wanted = sorted(cmd.plan.part_ids())
        known = {r["id"] for r in self.rows("""SELECT id FROM parts WHERE account_id=%s AND id=ANY(%s)
            UNION SELECT id::text FROM proposals WHERE account_id=%s AND id::text=ANY(%s)
            AND rejected_by IS NULL AND part IS NOT NULL""", wanted, self.owner, wanted)}
        if unknown := [p for p in wanted if p not in known]:
            raise HTTPException(422, {"code": "unknown_part", "parts": unknown[:20]})
        self.write("build_plans", cmd.projectID, update=bool(current), revision=revision + 1,
                   plan=Jsonb(cmd.plan.model_dump(mode="json")), author=self.author)

    def mark_step(self, cmd):
        self.live_project(cmd.projectID)
        key = uuid5(cmd.projectID, cmd.step)
        current = self.rows("SELECT 1 FROM build_progress WHERE account_id=%s AND id=%s", key)
        fields = {}
        if cmd.done is not None:
            fields["done"] = cmd.done
        if cmd.note is not None:
            fields["note"] = cmd.note.strip()
        if current and not fields:
            return
        self.write("build_progress", key, update=bool(current),
                   **({} if current else {"project_id": cmd.projectID, "step": cmd.step}), **fields)

    def reverse(self, cmd):
        receipt = self.one("receipts", cmd.receiptID)
        if self.rows("SELECT 1 FROM receipt_reversals WHERE account_id=%s AND receipt_id=%s", cmd.receiptID):
            raise HTTPException(409, "already_reversed")
        if self.rows("SELECT 1 FROM allocations WHERE account_id=%s AND receipt_id=%s AND installed>0", cmd.receiptID):
            raise HTTPException(409, "stock_installed")
        for row in self.rows("SELECT id FROM allocations WHERE account_id=%s AND receipt_id=%s AND quantity>0",
                             cmd.receiptID):
            self.write("allocations", row["id"], update=True, quantity=0)
        self.write("receipt_reversals", cmd.id, receipt_id=cmd.receiptID,
                   quantity=-receipt["quantity"], reason=cmd.reason)

    def apply(self, cmd, when):
        if isinstance(cmd, Project):
            name = cmd.name.strip()
            if self.rows("""SELECT 1 FROM projects WHERE account_id=%s AND lower(name)=lower(%s)
                            AND deleted_at IS NULL""", name):
                raise HTTPException(409, "duplicate_project")
            self.write("projects", cmd.id, name=name)
        elif isinstance(cmd, RenameProject):
            self.live_project(cmd.projectID)
            name = cmd.name.strip()
            if self.rows("""SELECT 1 FROM projects WHERE account_id=%s AND lower(name)=lower(%s)
                            AND deleted_at IS NULL AND id<>%s""", name, cmd.projectID):
                raise HTTPException(409, "duplicate_project")
            self.write("projects", cmd.projectID, update=True, name=name)
        elif isinstance(cmd, DeleteProject):
            self.delete_project(cmd.projectID, when)
        elif isinstance(cmd, SaveShop):
            fields = dict(name=cmd.name.strip(), address=cmd.address.strip(), latitude=cmd.latitude,
                          longitude=cmd.longitude, note=cmd.note.strip())
            shop = self.rows("SELECT deleted_at FROM shops WHERE account_id=%s AND id=%s", cmd.shopID)
            if shop and shop[0]["deleted_at"]:
                raise HTTPException(409, "shop_deleted")
            self.write("shops", cmd.shopID, update=bool(shop), **fields)
        elif isinstance(cmd, DeleteShop):
            shop = self.one("shops", cmd.shopID)
            if not shop["deleted_at"]:
                self.write("shops", cmd.shopID, update=True, deleted_at=when)
                stops = self.run_stops()
                kept = [s for s in stops if s["shopID"] != str(cmd.shopID)]
                if kept != stops:
                    self.write("runs", self.owner, update=True, stops=Jsonb(kept))
        elif isinstance(cmd, PlanRun):
            self.plan_run(cmd)
        elif isinstance(cmd, UseStock):
            self.use_stock(cmd)
        elif isinstance(cmd, Borrow):
            self.borrow(cmd)
        elif isinstance(cmd, (Install, Uninstall)):
            self.move_installed(cmd)
        elif isinstance(cmd, SetBuildPlan):
            self.set_build_plan(cmd)
        elif isinstance(cmd, MarkStep):
            self.mark_step(cmd)
        elif isinstance(cmd, ProposeLine):
            # The part may have been approved for another project since the agent read the catalog.
            if cmd.part and not cmd.partID and (known := self.catalog_match(cmd.part.model_dump(exclude_none=True))):
                cmd = cmd.model_copy(update={"part": None, "partID": known})
            self.check_new_line(cmd)
            part = cmd.part and cmd.part.model_dump(exclude_none=True)
            if part and cmd.part.price:
                part["price"] = self.stamped(cmd.part.price, when)
            if part and cmd.part.tags:
                part["tags"] = [{"name": name, "by": self.author} for name in cmd.part.tags]
            part = part and Jsonb(part)
            self.write("proposals", cmd.id, project_id=cmd.projectID, part_id=cmd.partID, part=part,
                       quantity=Decimal(cmd.quantity), reference=cmd.reference, author=self.author)
        elif isinstance(cmd, AddLine):
            self.add_line(cmd, when)
        elif isinstance(cmd, AddStock):
            self.add_stock(cmd, when)
        elif isinstance(cmd, SetPrice):
            self.one("parts", cmd.partID)
            if self.agent and not cmd.price:
                raise HTTPException(403, "engineer_required")
            self.write("parts", cmd.partID, update=True, price=cmd.price and Jsonb(self.stamped(cmd.price, when)))
        elif isinstance(cmd, SetPaid):
            self.one("active_receipts", cmd.receiptID)
            self.write("receipts", cmd.receiptID, update=True, currency=cmd.currency,
                       paid=None if cmd.paid is None else Decimal(cmd.paid))
        elif isinstance(cmd, TagPart):
            self.tag_part(cmd)
        elif isinstance(cmd, EditLine):
            line = self.checked_line(cmd.lineID, cmd.baseRevision)
            if cmd.partID is not None and cmd.partID != line["part_id"]:
                raise HTTPException(409, "part_changed")
            self.revise(line, line["part_id"], Decimal(cmd.quantity), reference=cmd.reference)
        elif isinstance(cmd, Reverse):
            self.reverse(cmd)
        elif isinstance(cmd, Receive):
            self.receive(cmd, when)
        elif isinstance(cmd, Approve):
            self.approve(cmd, when)
        elif isinstance(cmd, Reject):
            self.open_proposal(cmd.proposalID)
            self.write("proposals", cmd.proposalID, update=True, rejected_by=self.owner)
        elif isinstance(cmd, Cancel):
            if not self.one("order_balances", cmd.orderID)["remaining"]:
                raise HTTPException(409, "order_closed")
            self.write("purchase_orders", cmd.orderID, update=True, cancelled=True)
        else:
            line = self.checked_line(cmd.lineID, cmd.baseRevision)
            qty = Decimal(cmd.quantity)
            if isinstance(cmd, Propose):
                self.one("parts", cmd.partID)
                self.write("proposals", cmd.id, line_id=cmd.lineID, part_id=cmd.partID,
                           quantity=qty, base_revision=cmd.baseRevision, reference=cmd.reference,
                           author=self.author)
            elif qty > line["to_buy"]:
                raise HTTPException(409, "demand_exceeded")
            elif isinstance(cmd, Order):
                self.write("purchase_orders", cmd.id, line_id=cmd.lineID, part_id=line["part_id"], quantity=qty)
            elif isinstance(cmd, Allocate):
                receipt = self.one("active_receipts", cmd.receiptID)
                used = self.rows("""SELECT coalesce(sum(quantity),0) AS qty FROM allocations
                                     WHERE account_id=%s AND receipt_id=%s""", cmd.receiptID)[0]["qty"]
                if receipt["part_id"] != line["part_id"] or qty > receipt["quantity"] - used:
                    raise HTTPException(409, "stock_unavailable")
                self.write("allocations", cmd.id, line_id=cmd.lineID, receipt_id=cmd.receiptID, quantity=qty)
                if receipt["review"]:
                    self.write("receipts", cmd.receiptID, update=True, review=False)

    def receive(self, cmd, when):
        self.one("parts", cmd.partID)
        qty = Decimal(cmd.quantity)
        target = cmd.lineID
        if cmd.orderID:
            order = self.one("order_balances", cmd.orderID)
            if target or order["part_id"] != cmd.partID or qty > order["remaining"]:
                raise HTTPException(409, "order_mismatch")
            target = order["line_id"]
        if cmd.stockOnly:
            if target or cmd.lineIDs:
                raise HTTPException(422, "invalid_scope")
            review = False
        elif cmd.lineIDs:
            if target or len(set(cmd.lineIDs)) != len(cmd.lineIDs):
                raise HTTPException(422, "invalid_scope")
            # A grouped purchase cannot tell us how to split the physical receipt
            # after one project swaps SKUs. Hold it intact for explicit allocation.
            matching = self.rows("""SELECT id FROM demand WHERE account_id=%s
                AND part_id=%s AND quantity>0 AND id=ANY(%s)""", cmd.partID, cmd.lineIDs)
            review = len(matching) != len(cmd.lineIDs)
        elif target:
            line = self.one("demand", target)
            review = line["part_id"] != cmd.partID or not line["quantity"]
        else:
            # An offline purchase can arrive after its part left every project.
            review = not self.rows("""SELECT 1 FROM demand
                WHERE account_id=%s AND part_id=%s AND quantity>0 LIMIT 1""", cmd.partID)
        self.write("receipts", cmd.id, part_id=cmd.partID, quantity=qty,
                   order_id=cmd.orderID, review=review, created_at=when, currency=cmd.currency,
                   paid=None if cmd.paid is None else Decimal(cmd.paid))
        self.write("stock_movements", cmd.id, quantity=qty)
        if review or cmd.stockOnly:
            return
        # Read after the receipt reduces the incoming balance, within this transaction.
        lines = self.rows("""SELECT l.id,l.to_buy FROM line_balances l JOIN projects p
            ON p.account_id=l.account_id AND p.id=l.project_id
            WHERE l.account_id=%s AND l.part_id=%s AND l.to_buy>0
            ORDER BY p.name,l.id""", cmd.partID)
        for line in lines:
            if (target and target != line["id"]) or (cmd.lineIDs and line["id"] not in cmd.lineIDs):
                continue
            take = min(qty, line["to_buy"])
            self.write("allocations", uuid4(), receipt_id=cmd.id, line_id=line["id"], quantity=take)
            qty -= take
            if not qty:
                break

    def cursor(self):
        return self.rows("SELECT cursor FROM ledger_workspaces WHERE account_id=%s")[0]["cursor"]

    def snapshot(self):
        data = {"version": 1, "cursor": self.cursor(), "workspaceID": str(self.owner)}
        for table in ("parts", *TABLES):
            query = sql.SQL("SELECT * FROM {} WHERE account_id=%s ORDER BY id").format(sql.Identifier(table))
            data[table] = [wire(row) for row in self.rows(query)]
        for part in data["parts"]:
            part["unit"] = "each"
        data["balances"] = [wire(row) for row in self.rows(
            """SELECT b.*, i.installed FROM line_balances b JOIN line_installed i USING (account_id, id)
               WHERE b.account_id=%s ORDER BY b.id""")]
        return data

    def changes(self, after, limit):
        head = self.cursor()
        if after > head:
            raise HTTPException(409, "cursor_ahead")
        events = [r["event"] for r in self.rows("""SELECT event FROM ledger_events
            WHERE account_id=%s AND cursor>%s ORDER BY cursor LIMIT %s""", after, limit)]
        return {"version": 1, "workspaceID": str(self.owner), "head": head,
                "cursor": events[-1]["cursor"] if events else after, "events": events}


def migrate(db):
    for row in db.execute("""SELECT id FROM accounts a WHERE NOT EXISTS
            (SELECT 1 FROM ledger_workspaces w WHERE w.account_id=a.id)""").fetchall():
        Ledger(db, row["id"]).bootstrap()
    # The prototype release may have recorded purchases during a rollback.
    for row in db.execute("""SELECT DISTINCT account_id FROM purchases p WHERE NOT EXISTS
            (SELECT 1 FROM ledger_events e
             WHERE e.account_id=p.account_id AND e.command_id=p.id)""").fetchall():
        Ledger(db, row["account_id"]).import_purchases()
