"""The workspace as one snapshot, and the planner behind `diff`, `propose` and the MCP tools."""
import csv
import io
import json
from decimal import Decimal
from typing import Annotated, Literal
from uuid import uuid4

from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from partrun.api import Problem

DETAILS = ("manufacturer", "material", "dimensions", "package", "value")
# What someone needs to print a part, besides its mesh. Notes are optional.
PRINT_DETAILS = ("material", "nozzle", "settings")
# The iPhone exports the same columns.
COLUMNS = ("project", "part_id", "code", "name", "quantity", "unit", "reference", "revision",
           "category", *DETAILS, "spec")
# Read from a file for new parts only. Not in the export: a saved file would bring old prices back.
NEW_PART_COLUMNS = ("price", "currency", "price_url", "tags")
Short = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=100)]
Long = Annotated[str, StringConstraints(strip_whitespace=True, max_length=240)]


Tag = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=40, pattern=r"^[^,\r\n]+$")]


class Price(BaseModel):
    """What one piece costs now, from the page that sells it."""
    model_config = ConfigDict(extra="forbid")
    amount: Annotated[str, StringConstraints(strip_whitespace=True, pattern=r"^(0|[1-9][0-9]{0,11})(\.[0-9]{1,4})?$")] = Field(
        description="Price of one piece as plain digits, such as 12.50. Divide a pack's price by its count.")
    currency: Annotated[str, StringConstraints(strip_whitespace=True, to_upper=True, pattern=r"^[A-Za-z]{3}$")] = Field(
        description="Three-letter code of the currency the page shows, such as TRY. Never convert.")
    url: Annotated[str, StringConstraints(strip_whitespace=True, pattern=r"^https://", max_length=1000)] | None = Field(
        None, description="HTTPS link to the product page you read it from")


class PartPrice(Price):
    part: Short = Field(description="Part number or part ID, already in the catalog")


class NewPart(BaseModel):
    """Catalog details for a part the workspace doesn't have yet."""
    model_config = ConfigDict(extra="forbid")
    name: Short
    category: Literal["mechanical", "electronic", "printed"]
    spec: Long = ""
    manufacturer: Short | None = None
    material: Short | None = None
    dimensions: Short | None = None
    package: Short | None = None
    value: Short | None = None
    price: Price | None = Field(None, description="Only from a live product page. Leave out if you couldn't open one.")
    tags: Annotated[list[Tag], Field(max_length=20)] | None = Field(None, description="Words to find it by, such as fastener")


class Change(BaseModel):
    """What one project should need of one part."""
    model_config = ConfigDict(extra="forbid")
    part: Short = Field(description="Part number or part ID")
    quantity: int = Field(ge=0, le=999999, description="Total the project needs, not the difference. 0 removes the line.")
    reference: Long | None = Field(None, description="Where the need comes from, such as designators or a drawing. Omit to keep it.")
    swap_to: Short | None = Field(None, description="Part number or ID of a catalog part that replaces this one.")
    new_part: NewPart | None = Field(None, description="Required when the part isn't in the catalog.")
    base_revision: int | None = Field(None, description="Line revision you read. Planning fails if the line has changed since.")


def number(value):
    return int(Decimal(value))


class Workspace:
    def __init__(self, snapshot):
        self.id = snapshot["workspaceID"]
        self.cursor = snapshot["cursor"]
        self.projects = {p["id"]: p["name"] for p in snapshot["projects"] if not p.get("deleted_at")}
        self.parts = {p["id"]: p for p in snapshot["parts"]}
        self.demand = {d["id"]: d for d in snapshot["demand"]}
        self.balances = {b["id"]: b for b in snapshot["balances"]}
        self.proposals = snapshot["proposals"]
        self.plans = {b["id"]: b for b in snapshot.get("build_plans", [])}
        reversed_receipts = {r["receipt_id"] for r in snapshot["receipt_reversals"]}
        self.received, self.taken, self.installed, self.review = {}, {}, {}, set()
        receipts = {r["id"]: r for r in snapshot["receipts"] if r["id"] not in reversed_receipts}
        self.receipts, self.allocations = receipts, snapshot["allocations"]
        for receipt in receipts.values():
            part = receipt["part_id"]
            self.received[part] = self.received.get(part, 0) + number(receipt["quantity"])
            if receipt["review"]:
                self.review.add(part)
        held = {r["id"]: number(r["quantity"]) for r in receipts.values() if r["review"]}
        for allocation in snapshot["allocations"]:
            if receipt := receipts.get(allocation["receipt_id"]):
                part = receipt["part_id"]
                self.taken[part] = self.taken.get(part, 0) + number(allocation["quantity"])
                # Installed pieces stay the line's, but are no longer on hand. An older server doesn't send them.
                self.installed[part] = self.installed.get(part, 0) + number(allocation.get("installed", 0))
                if receipt["id"] in held:
                    held[receipt["id"]] -= number(allocation["quantity"])
        # Free stock in lots held for review, which approval doesn't touch.
        self.held = {}
        for key, quantity in held.items():
            part = receipts[key]["part_id"]
            self.held[part] = self.held.get(part, 0) + quantity

    @classmethod
    def read(cls, client):
        return cls(client.get("v1/snapshot"))

    def free(self, part):
        return self.received.get(part, 0) - self.taken.get(part, 0)

    def project(self, name):
        if name in self.projects:
            return name
        matches = [key for key, value in self.projects.items() if value.casefold() == name.strip().casefold()]
        if matches:
            return matches[0]
        known = ", ".join(sorted(self.projects.values())) or "none yet"
        raise Problem(f"No project named “{name}”. Projects: {known}. "
                      "If it's new, create it with: partrun projects create NAME", "unknown_project")

    def find(self, reference):
        """A catalog part by ID or part number, or None."""
        if reference in self.parts:
            return self.parts[reference]
        matches = [p for p in self.parts.values() if p["code"].casefold() == reference.strip().casefold()]
        if len(matches) > 1:
            options = "; ".join(f"{p['id']} ({p['name']})" for p in matches)
            raise Problem(f"Several parts use the number {reference}. Use one of these IDs: {options}", "ambiguous_part")
        return matches[0] if matches else None

    def lines(self, project=None):
        rows = []
        for line in self.demand.values():
            if not number(line["quantity"]) or (project and line["project_id"] != project):
                continue
            part, balance = self.parts[line["part_id"]], self.balances[line["id"]]
            rows.append({
                "project": self.projects[line["project_id"]], "line_id": line["id"], "part_id": part["id"],
                "code": part["code"], "name": part["name"], "spec": part["spec"], **part["metadata"], **extras(part),
                "quantity": number(line["quantity"]), "installed": number(balance.get("installed", 0)),
                "reserved": number(balance["reserved"]),
                "incoming": number(balance["incoming"]), "to_buy": number(balance["to_buy"]),
                "revision": line["revision"], "reference": line["reference"],
            })
        return sorted(rows, key=lambda r: (r["project"].casefold(), r["code"].casefold(), r["line_id"]))

    def project_list(self):
        result = []
        for key, name in sorted(self.projects.items(), key=lambda p: p[1].casefold()):
            lines = self.lines(key)
            result.append({"project": name, "project_id": key, "parts": len(lines),
                           "parts_to_buy": sum(1 for line in lines if line["to_buy"] and not printed(line)),
                           "parts_to_print": sum(1 for line in lines if left_to_print(line))})
        return result

    def unprinted(self, project=None):
        """Printed parts not made yet, one row per part. Copies on the printer still count."""
        rows = {}
        for line in self.lines(project):
            if left := left_to_print(line):
                row = rows.setdefault(line["part_id"], {
                    "part_id": line["part_id"], "code": line["code"], "name": line["name"], "spec": line["spec"],
                    "to_print": 0, "printing": 0, "free_stock": self.free(line["part_id"]), "projects": {}})
                row["to_print"] += left
                row["printing"] += line["incoming"]
                row["projects"][line["project"]] = row["projects"].get(line["project"], 0) + left
        return sorted(rows.values(), key=lambda r: r["code"].casefold())

    def missing(self, project=None):
        """One row per part, as a shopper sees it. Printed parts are made, so they aren't here."""
        rows = {}
        for line in self.lines(project):
            if line["to_buy"] and not printed(line):
                row = rows.setdefault(line["part_id"], {
                    "part_id": line["part_id"], "code": line["code"], "name": line["name"], "spec": line["spec"],
                    "to_buy": 0, "free_stock": self.free(line["part_id"]), "projects": {}})
                row["to_buy"] += line["to_buy"]
                row["projects"][line["project"]] = row["projects"].get(line["project"], 0) + line["to_buy"]
        return sorted(rows.values(), key=lambda r: r["code"].casefold())

    def print_sources(self, part_id):
        """How each project's plan prints a part, and the mesh to export from that project's model."""
        found = []
        for key, build in self.plans.items():
            if key not in self.projects:
                continue
            plan = build["plan"]
            spec = next((s for s in plan.get("parts", []) if s["partID"] == part_id), {})
            plate = next((p for p in plan.get("plates", []) if not p.get("trial")
                          and any(i["partID"] == part_id for i in p["items"])), {})
            if spec or plate:
                details = {field: spec.get(field) or plate.get(field) for field in PRINT_DETAILS}
                details |= {"notes": spec.get("notes"), "mesh": spec.get("mesh")}
                found.append({"project": self.projects[key], **{k: v for k, v in details.items() if v}})
        return sorted(found, key=lambda f: f["project"].casefold())

    def cost(self, project):
        """What the project cost so far and what the rest should cost. Currencies are never added together."""
        key = self.project(project)
        paid, estimated, rows, unpriced = {}, {}, [], []
        for line in self.lines(key):
            spent, pieces = {}, 0
            for allocation in self.allocations:
                receipt = self.receipts.get(allocation["receipt_id"])
                if (allocation.get("line_id") != line["line_id"] or not receipt or receipt["part_id"] != line["part_id"]
                        or receipt.get("paid") is None):
                    continue
                share = Decimal(allocation["quantity"])
                if share:
                    spent[receipt["currency"]] = (spent.get(receipt["currency"], 0)
                                                  + Decimal(receipt["paid"]) * share / Decimal(receipt["quantity"]))
                    pieces += int(share)
            rest, price = max(0, line["quantity"] - pieces), line["price"]
            row = {"code": line["code"], "name": line["name"], "quantity": line["quantity"],
                   "paid": {c: money(a) for c, a in spent.items()}, "pieces_paid": pieces,
                   "estimated": {price["currency"]: money(Decimal(price["amount"]) * rest)} if rest and price else {}}
            for currency, amount in spent.items():
                paid[currency] = paid.get(currency, 0) + amount
            if rest and price:
                estimated[price["currency"]] = estimated.get(price["currency"], 0) + Decimal(price["amount"]) * rest
            # A printed part costs filament, which few people price. It counts only once it has a price.
            row["priced"] = not rest or bool(price)
            if not row["priced"] and not printed(line):
                unpriced.append(line["code"])
            rows.append(row)
        total = {c: paid.get(c, 0) + estimated.get(c, 0) for c in {*paid, *estimated}}
        counted = sum(1 for row in rows if row["priced"]) + len(unpriced)
        return {"project": self.projects[key],
                **{name: {c: money(a) for c, a in sorted(amounts.items())}
                   for name, amounts in (("paid", paid), ("estimated", estimated), ("total", total))},
                "parts": counted, "priced": counted - len(unpriced), "unpriced": unpriced, "lines": rows}

    def stock(self, query=None, category=None, tag=None, free=False):
        needle = (query or "").strip().casefold()
        lines = self.lines()
        rows = []
        for part in sorted(self.parts.values(), key=lambda p: (p["code"].casefold(), p["id"])):
            more = extras(part)
            text = " ".join([part["id"], part["code"], part["name"], part["spec"], *part["metadata"].values(), *more["tags"]])
            if (needle in text.casefold() and (not category or part["metadata"].get("category") == category)
                    and (not tag or tag.strip().casefold() in [t.casefold() for t in more["tags"]])
                    and (not free or self.free(part["id"]) > 0)):
                own = [line for line in lines if line["part_id"] == part["id"]]
                rows.append({"part_id": part["id"], "code": part["code"], "name": part["name"], "spec": part["spec"],
                             **part["metadata"], **more, "on_hand": self.received.get(part["id"], 0) - self.installed.get(part["id"], 0),
                             "free": self.free(part["id"]), "incoming": sum(line["incoming"] for line in own),
                             "needed": sum(line["quantity"] for line in own),
                             "installed": self.installed.get(part["id"], 0),
                             "projects": {line["project"]: line["quantity"] for line in own},
                             "needs_review": part["id"] in self.review})
                if printed(part["metadata"]):
                    rows[-1]["printed_in"] = self.print_sources(part["id"])
        return rows

    def pending(self):
        """Proposals waiting for the engineer. A stale one can no longer be applied."""
        result = []
        for item in self.proposals:
            if item["approved_by"] or item["rejected_by"]:
                continue
            line = self.demand.get(item["line_id"])
            part = self.parts.get(item["part_id"]) or item["part"]
            quantity = number(item["quantity"])
            row = {"id": item["id"], "by": item["author"] or "engineer", "code": part["code"], "name": part["name"],
                   "from": 0, "to": quantity}
            if line:
                before = self.parts[line["part_id"]]
                swap = before["id"] != item["part_id"]
                action = "swap" if swap else "remove" if not quantity else "change"
                row |= {"project": self.projects[line["project_id"]], "action": action,
                        "from": number(line["quantity"]), "stale": line["revision"] != item["base_revision"]}
                if swap:
                    row["replaces"] = before["code"]
                if item["reference"] is not None and item["reference"] != line["reference"]:
                    row["reference"] = item["reference"]
            else:
                row |= {"project": self.projects[item["project_id"]], "action": "add",
                        "new_part": item["part"], "reference": item["reference"] or "",
                        "stale": bool(item["part_id"]) and self.line(item["project_id"], item["part_id"]) is not None}
            result.append(row)
        return sorted(result, key=lambda r: (r["project"].casefold(), r["code"].casefold(), r["id"]))

    def line(self, project, part):
        return next((d for d in self.demand.values() if d["project_id"] == project and d["part_id"] == part
                     and number(d["quantity"])), None)

    # Build plans

    def build(self, project):
        """The project's build plan as written, with revision 0 when it has none."""
        key = self.project(project)
        saved = self.plans.get(key)
        return {"project": self.projects[key], "project_id": key, "revision": saved["revision"] if saved else 0,
                "author": saved["author"] if saved else None,
                "plan": saved["plan"] if saved else {"notes": "", "plates": [], "parts": [], "steps": []}}

    def waiting_parts(self):
        """New parts in open proposals, by proposal ID. Approval gives the part that ID."""
        return {p["id"]: p for p in self.proposals if p["part"] and not p["approved_by"] and not p["rejected_by"]}

    def code_of(self, part_id):
        """The part number, including a part still waiting in a proposal."""
        part = self.parts.get(part_id) or (self.waiting_parts().get(part_id) or {}).get("part") or {}
        return part.get("code", part_id)

    def part_key(self, reference, project=None):
        """A part ID for a plan: a catalog part by ID or number, or a proposed new part by ID or number.
        When several projects propose the same new part, the project's own proposal counts."""
        if part := self.find(reference):
            return part["id"]
        waiting = self.waiting_parts()
        if reference in waiting:
            return reference
        matches = [key for key, p in waiting.items() if p["part"]["code"].casefold() == reference.strip().casefold()]
        matches = [key for key in matches if waiting[key]["project_id"] == project] or matches
        if len(matches) > 1:
            raise Problem(f"Several proposed parts use the number {reference}. Use a proposal ID: {', '.join(matches)}",
                          "ambiguous_part")
        if not matches:
            raise Problem(f"{reference} isn't in the catalog or in a proposal. Propose it first.", "unknown_part")
        return matches[0]

    def resolve_plan(self, project, plan):
        """The plan with part numbers turned into part IDs, and what it will look like. Nothing is sent."""
        key = self.project(project)
        if not isinstance(plan, dict):
            raise Problem("A build plan is a JSON object with plates, parts and steps.", "invalid_plan")
        problems, resolved = [], json.loads(json.dumps(plan))

        def key_of(reference, where):
            if not isinstance(reference, str):
                problems.append(f"{where}: needs a part number or ID")
                return reference
            try:
                return self.part_key(reference, key)
            except Problem as error:
                problems.append(f"{where}: {error}")
                return reference

        def entries(field):
            value = resolved.get(field) or []
            return [x for x in value if isinstance(x, dict)] if isinstance(value, list) else []

        for plate in entries("plates"):
            for item in plate.get("items") or []:
                if isinstance(item, dict):
                    item["partID"] = key_of(item.get("partID"), f"plate {plate.get('id')}")
        for spec in entries("parts"):
            spec["partID"] = key_of(spec.get("partID"), "print spec")
        for step in entries("steps"):
            if isinstance(step.get("parts"), list):
                step["parts"] = [key_of(ref, f"step {step.get('id')}") for ref in step["parts"]]
        if problems:
            raise Problem("\n".join(problems), "invalid_plan")
        try:
            summary = self.plan_summary(key, resolved)
        except (KeyError, TypeError, AttributeError):
            # The server says exactly which field is wrong.
            summary = {"notes": ["The plan's shape is off. Sending it shows which field is wrong."]}
        return resolved, summary

    def print_gaps(self, plan, part_id, part):
        """Which print details neither the plan nor the part gives. Empty for a part that isn't printed."""
        details = part.get("metadata") or part
        if details.get("category") != "printed":
            return []
        given = [spec for spec in plan.get("parts", []) if spec["partID"] == part_id]
        given += [p for p in plan.get("plates", []) if any(i["partID"] == part_id for i in p["items"])]
        return [field for field in PRINT_DETAILS
                if not any(entry.get(field) for entry in given) and not (field == "material" and details.get(field))]

    def plan_summary(self, key, plan):
        mine = {d["part_id"]: number(d["quantity"]) for d in self.demand.values()
                if d["project_id"] == key and number(d["quantity"])}
        for proposal in self.proposals:
            if proposal["project_id"] == key and not proposal["approved_by"] and not proposal["rejected_by"]:
                mine.setdefault(proposal["part_id"] or proposal["id"], number(proposal["quantity"]))
        printed, notes = {}, []
        for plate in plan.get("plates", []):
            if plate.get("trial"):
                continue
            for item in plate["items"]:
                printed[item["partID"]] = printed.get(item["partID"], 0) + item["quantity"]

        code = self.code_of
        for part_id, count in sorted(printed.items(), key=lambda p: code(p[0]).casefold()):
            if part_id not in mine:
                notes.append(f"{code(part_id)} is on a plate but not in this project's BOM or proposals.")
            elif mine[part_id] != count:
                notes.append(f"{code(part_id)}: the production plates print {count}, the BOM needs {mine[part_id]}.")
        loose, gaps, waiting = [], [], self.waiting_parts()
        for part_id in sorted(mine, key=lambda p: code(p).casefold()):
            part = self.parts.get(part_id) or (waiting.get(part_id) or {}).get("part") or {}
            if (part.get("metadata") or part).get("category") != "printed":
                continue
            if not any(i["partID"] == part_id for p in plan.get("plates", []) for i in p["items"]):
                loose.append(code(part_id))
            if missing := self.print_gaps(plan, part_id, part):
                gaps.append({"part": code(part_id), "missing": missing})
        if loose:
            notes.append(f"Not on a plate: {', '.join(loose)}.")
        notes += gap_notes(gaps)
        plates = plan.get("plates", [])
        return {"plates": len(plates), "trial_plates": sum(1 for p in plates if p.get("trial")),
                "print_specs": len(plan.get("parts", [])), "steps": len(plan.get("steps", [])),
                "grams": round(sum(p.get("grams") or 0 for p in plates if not p.get("trial")), 2),
                "minutes": round(sum(p.get("minutes") or 0 for p in plates if not p.get("trial")), 1),
                "missing_print_details": gaps, "notes": notes}

    # Planning

    def plan(self, project, changes, complete=False):
        """Compare the wanted changes with approved demand. Nothing is sent."""
        project = self.project(project)
        steps, problems, seen = [], [], set()
        for change in changes:
            try:
                step = self.step(project, change)
                if step["part_id"] in seen:
                    raise Problem("appears more than once. Combine the rows into one total.")
                seen.add(step["part_id"])
                steps.append(step)
            except Problem as error:
                problems.append(f"{change.part}: {error}")
        if problems:
            raise Problem("\n".join(problems), "invalid_plan")
        if complete:
            for line in self.lines(project):
                if line["part_id"] not in seen:
                    steps.append(self.step(project, Change(part=line["part_id"], quantity=0)))
        return steps

    def step(self, project, change):
        part = self.find(change.part)
        line = self.line(project, part["id"]) if part else None
        step = {"project": self.projects[project], "part_id": part["id"] if part else change.part.casefold(),
                "code": part["code"] if part else change.part,
                "name": part["name"] if part else change.new_part.name if change.new_part else "",
                "action": "none", "from": 0, "to": change.quantity, "to_buy_before": 0, "to_buy_after": 0,
                "free_stock": self.free(part["id"]) if part else 0, "command": None, "already_proposed": False}
        if part and change.new_part:
            self.check_same_part(part, change.new_part)
            if change.new_part.price or change.new_part.tags:
                step["note"] = "already in the catalog, so its price and tags weren't changed. Set those directly."
        if change.base_revision is not None and (not line or line["revision"] != change.base_revision):
            now = f"revision {line['revision']}" if line else "no longer in this project"
            raise Problem(f"you read revision {change.base_revision}, and it is now {now}. Read the BOM again.")
        if line:
            self.step_existing(project, change, line, step)
        else:
            self.step_new(project, change, part, step)
        if step["action"] in ("add", "change", "swap"):
            # Approval reserves free stock before anything goes on the shopping list.
            target = step["command"].get("partID")
            usable = self.free(target) - self.held.get(target, 0) if target in self.parts else 0
            step["to_buy_after"] = max(0, step["to_buy_after"] - usable)
        if step["command"]:
            step["already_proposed"] = any(self.same(step["command"], p) for p in self.proposals
                                           if not p["approved_by"] and not p["rejected_by"])
            if step["to"]:
                self.step_print_details(project, step)
        return step

    def step_print_details(self, project, step):
        """Says which print details a printed part still lacks. A warning: the part can be proposed without them."""
        part_id, new = step["command"].get("partID"), step["command"].get("part")
        if new:
            # Proposed before, so the plan may already name it by its proposal.
            part_id = next((key for key, p in self.waiting_parts().items() if p["project_id"] == project
                            and p["part"]["code"].casefold() == new["code"].casefold()), None)
        plan = (self.plans.get(project) or {}).get("plan") or {}
        if missing := self.print_gaps(plan, part_id, new or self.parts[part_id]):
            step["missing_print_details"] = missing

    def step_existing(self, project, change, line, step):
        target = line["part_id"]
        if change.swap_to:
            other = self.find(change.swap_to)
            if not other:
                raise Problem(f"can't swap to {change.swap_to}, which isn't in the catalog. "
                              "Add it as a new part and set this one to 0.")
            if other["id"] != target and self.line(project, other["id"]):
                raise Problem(f"can't swap to {other['code']}, which this project already uses. "
                              "Change that line and set this one to 0.")
            if not change.quantity:
                raise Problem("a swap needs a quantity of at least 1.")
            target = other["id"]
        balance = self.balances[line["id"]]
        before, reserved = number(line["quantity"]), number(balance["reserved"])
        step |= {"from": before, "to_buy_before": number(balance["to_buy"]), "to_buy_after": number(balance["to_buy"])}
        reference = change.reference if change.reference != line["reference"] else None
        if target == line["part_id"] and change.quantity == before and reference is None:
            return
        command = {"type": "propose", "lineID": line["id"], "baseRevision": line["revision"],
                   "partID": target, "quantity": str(change.quantity)}
        if reference is not None:
            command["reference"] = step["reference"] = reference
        if target != line["part_id"]:
            other = self.parts[target]
            step |= {"action": "swap", "replaces": step["code"], "code": other["code"], "name": other["name"],
                     "free_stock": self.free(target), "to_buy_after": change.quantity}
        else:
            covered = reserved + number(balance.get("installed", 0)) + number(balance["ordered"])
            after = max(0, change.quantity - covered)
            step |= {"action": "change" if change.quantity else "remove", "to_buy_after": after}
        step["command"] = command

    def step_new(self, project, change, part, step):
        if change.swap_to:
            raise Problem("isn't in this project, so there is nothing to swap.")
        if not change.quantity:
            raise Problem("isn't in this project, so there is nothing to remove.")
        if not part and not change.new_part:
            raise Problem("isn't in the catalog. Give its name and category to add it.")
        command = {"type": "proposeLine", "projectID": project, "quantity": str(change.quantity),
                   "reference": change.reference or ""}
        if part:
            command["partID"] = part["id"]
        else:
            command["part"] = {"code": change.part, **change.new_part.model_dump(exclude_none=True)}
            step["new_part"] = command["part"]
        step |= {"action": "add", "to_buy_after": change.quantity, "reference": command["reference"],
                 "command": command}

    @staticmethod
    def check_same_part(part, wanted):
        # The same part number from another maker, or in another package, is another part.
        known = part["metadata"]
        different = [key for key in ("category", *DETAILS)
                     if known.get(key) and getattr(wanted, key)
                     and known[key].casefold() != getattr(wanted, key).casefold()]
        if different:
            raise Problem(f"the catalog part with this number has a different {', '.join(different)}. "
                          f"Use part ID {part['id']} if it is the same part, or a more specific part number if it isn't.")

    @staticmethod
    def same(command, proposal):
        if number(proposal["quantity"]) != int(command["quantity"]):
            return False
        if command["type"] == "propose":
            return (proposal["line_id"], proposal["base_revision"], proposal["part_id"], proposal["reference"]) == (
                command["lineID"], command["baseRevision"], command["partID"], command.get("reference"))
        return (proposal["line_id"] is None and proposal["project_id"] == command["projectID"]
                and proposal["part_id"] == command.get("partID")
                and undated(proposal["part"]) == undated(command.get("part"))
                and (proposal["reference"] or "") == command["reference"])


def printed(details):
    return details.get("category") == "printed"


def left_to_print(line):
    return line["to_buy"] + line["incoming"] if printed(line) else 0


def money(amount):
    """Plain digits with at least the cents, so scripts and people read the same number."""
    value = Decimal(amount).quantize(Decimal("0.0001")).normalize()
    return format(value if value.as_tuple().exponent < -2 else value.quantize(Decimal("0.01")), "f")


def extras(part):
    """Tag names and the estimate. An older server sends neither."""
    return {"tags": [t["name"] for t in part.get("tags") or []], "price": part.get("price")}


def undated(part):
    """A proposed part without what can change while it waits."""
    return {k: v for k, v in (part or {}).items() if k not in ("price", "tags")}


def gap_notes(gaps):
    """One line for each set of missing print details, so a long BOM stays readable."""
    groups = {}
    for gap in gaps:
        groups.setdefault(tuple(gap["missing"]), []).append(gap["part"])
    return [f"No {' or '.join(missing)} for: {', '.join(parts)}. Look in the repository and add them to the build plan. "
            "If it doesn't say, leave them out and tell the engineer." for missing, parts in groups.items()]


def create_project(client, name):
    """Create an empty project. A name already in use returns that project, so a repeat is harmless."""
    def existing():
        rows = Workspace.read(client).project_list()
        return next((r for r in rows if r["project"].casefold() == name.strip().casefold()), None)

    if row := existing():
        return {**row, "created": False}
    body = {"type": "project", "id": str(uuid4()), "name": name}
    try:
        client.command(body)
    except Problem as error:
        # Someone else created it since the read.
        if error.code == "duplicate_project" and (row := existing()):
            return {**row, "created": False}
        raise
    return {"project": name.strip(), "project_id": body["id"], "parts": 0, "parts_to_buy": 0, "parts_to_print": 0,
            "created": True}


def submit(client, steps, source=None, agent_ref=None):
    """Send each planned change as its own proposal. Returns the steps with their proposal IDs."""
    waiting = [s for s in steps if s["command"] and not s["already_proposed"]]
    for done, step in enumerate(waiting):
        body = {**step["command"], "id": str(uuid4())}
        if source:
            body["source"] = source
        if agent_ref:
            body["agentRef"] = agent_ref
        try:
            client.command(body)
        except Problem as error:
            raise Problem(f"{step['code']}: {error} Proposed {done} of {len(waiting)}. "
                          "Running the same command again skips those.", error.code) from error
        step["proposal_id"] = body["id"]
    return steps


def catalog_part(data, reference):
    part = data.find(reference)
    if not part:
        raise Problem(f"{reference} isn't in the catalog yet. A part still waiting for the engineer takes its price and "
                      "tags with the proposal.", "unknown_part")
    return part


def set_prices(client, prices):
    """Record estimates. Every part is found before anything is sent."""
    data = Workspace.read(client)
    found = [(catalog_part(data, price.part), price) for price in prices]
    result = []
    for part, price in found:
        value = price.model_dump(exclude={"part"}, exclude_none=True)
        client.command({"type": "setPrice", "id": str(uuid4()), "partID": part["id"], "price": value})
        result.append({"code": part["code"], "price": value, "was": part.get("price")})
    return result


def model_storage(client):
    """The account's room for 3D models on the server, and what each one takes there. Sizes in bytes."""
    data = client.get("v1/storage")
    return {"limit": data["limit"], "used": data["used"], "free": max(0, data["limit"] - data["used"]),
            "models": [{"project": m["project"], "id": m["projectID"], "on_server": m["stored"],
                        "saved_on_iphone": m["kept"], "updated": m["updated"]} for m in data["models"]]}


def delete_model(client, project):
    """Deletes the server's copy of a project's model. The server refuses when no iPhone has saved it."""
    key = Workspace.read(client).project(project)
    model = next((m for m in model_storage(client)["models"] if m["id"] == key), None)
    if model is None:
        raise Problem("This project has no 3D model.", "record_missing")
    if model["on_server"]:
        client.call("DELETE", f"v1/projects/{key}/model", retry=True)
    return {"project": model["project"], "id": key, "freed": model["on_server"]}


def tag_part(client, reference, add=(), remove=()):
    part = catalog_part(Workspace.read(client), reference)
    event = client.command({"type": "tagPart", "id": str(uuid4()), "partID": part["id"],
                            "add": list(add), "remove": list(remove)})
    saved = next(iter(event["upserts"].get("parts", [])), part)
    return {"code": part["code"], "tags": extras(saved)["tags"]}


def send_plan(client, project, plan, base_revision=None, agent_ref=None, source=None):
    """Replace the project's build plan. Without base_revision, the plan read just now is replaced."""
    data = Workspace.read(client)
    build = data.build(project)
    resolved, summary = data.resolve_plan(project, plan)
    base = build["revision"] if base_revision is None else base_revision
    body = {"type": "setBuildPlan", "id": str(uuid4()), "projectID": build["project_id"], "baseRevision": base,
            "plan": resolved}
    if agent_ref:
        body["agentRef"] = agent_ref
    if source:
        body["source"] = source
    try:
        event = client.command(body)
    except Problem as error:
        if error.code == "stale_revision":
            raise Problem("Someone changed this build plan since you read it. Read it again with: partrun build show",
                          error.code) from error
        raise
    return {**summary, "project": build["project"], "revision": event["upserts"]["build_plans"][0]["revision"]}


def public(steps):
    """Steps without the wire format."""
    return [{k: v for k, v in step.items() if k != "command"} for step in steps]


# CSV

def read_csv(text, project):
    rows = csv.DictReader(io.StringIO(text.removeprefix("\ufeff")))
    names = [(name or "").strip().lower() for name in rows.fieldnames or []]
    unknown = [name for name in names if name not in (*COLUMNS, *NEW_PART_COLUMNS)]
    if unknown or "quantity" not in names or not {"code", "part_id"} & set(names) or len(set(names)) != len(names):
        raise Problem(("Unknown columns: " + ", ".join(n or "(blank)" for n in unknown) + ". " if unknown else "")
                      + "The file needs quantity, and code or part_id. Columns it can have: " + ", ".join((*COLUMNS, *NEW_PART_COLUMNS)) + ".",
                      "invalid_file")
    rows.fieldnames = names
    changes, problems = [], []
    for row in rows:
        where = f"line {rows.line_num}"
        if None in row or None in row.values():
            problems.append(f"{where}: has a different number of cells than the header")
            continue
        cells = {key: unescape(value.strip()) for key, value in row.items()}
        if not any(cells.values()):
            continue

        def cell(name):
            return cells.get(name) or None

        try:
            if cell("project") and cell("project").casefold() != project.casefold():
                raise ValueError(f"belongs to project {cell('project')}, not {project}")
            if (cell("unit") or "each") != "each":
                raise ValueError("PartRun counts whole pieces. Use each as the unit.")
            quantity, revision = cell("quantity") or "", cell("revision")
            if not (quantity.isascii() and quantity.isdigit()):
                raise ValueError("quantity must be a whole number")
            if revision and not (revision.isascii() and revision.isdigit()):
                raise ValueError("revision must be a whole number")
            if not (cell("part_id") or cell("code")):
                raise ValueError("needs a code or part_id")
            new = None
            if not cell("part_id") and cell("name") and cell("category"):
                new = NewPart(name=cell("name"), category=cell("category").lower(), spec=cell("spec") or "",
                              **{key: cell(key) for key in DETAILS},
                              price={"amount": cell("price") or "", "currency": cell("currency") or "", "url": cell("price_url")}
                              if any(cell(key) for key in NEW_PART_COLUMNS[:3]) else None,
                              tags=[t for t in (cell("tags") or "").split(";") if t.strip()] or None)
            elif any(cell(key) for key in NEW_PART_COLUMNS):
                raise ValueError("price and tags go with a new part's name and category. For a part in the catalog, "
                                 "use: partrun price and partrun tag")
            changes.append(Change(part=cell("part_id") or cell("code"), quantity=int(quantity),
                                  reference=cell("reference"), new_part=new,
                                  base_revision=int(revision) if revision else None))
        except ValueError as error:
            problems.append(f"{where}: {explain(error)}")
    if problems:
        raise Problem("\n".join(problems), "invalid_file")
    if not changes:
        raise Problem("The file has no parts in it.", "invalid_file")
    return changes


def explain(error):
    """Pydantic errors are long. Keep the field and the reason."""
    if hasattr(error, "errors"):
        return "; ".join(f"{'.'.join(map(str, e['loc']))}: {e['msg']}" for e in error.errors())
    return str(error)


def unescape(value):
    return value[1:] if value[:1] == "'" and value[1:].strip()[:1] in tuple("=+-@") else value


def write_csv(lines):
    out = io.StringIO()
    writer = csv.writer(out, quoting=csv.QUOTE_ALL, lineterminator="\r\n")
    writer.writerow(COLUMNS)
    for line in lines:
        values = [str({**line, "unit": "each"}.get(column) or "") for column in COLUMNS]
        # A spreadsheet would run these as formulas.
        writer.writerow(["'" + v if v.strip()[:1] in tuple("=+-@") else v for v in values])
    return out.getvalue()
