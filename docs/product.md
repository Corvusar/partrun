# Product brief

PartRun is a workspace for people building physical things with engineering agents. It links the requirements a project accumulates at a desk to the decisions, purchases, and measurements that happen in the field. The first user is an independent builder doing mechanical and electronics sourcing across several projects. Use a real hardware run around Karaköy or Perpa as the first field test.

## The field loop

An engineer or Codex proposes bearing and fastener requirements from a project and publishes an approved change to its BOM. PartRun combines eligible requirements across projects and shows what still needs buying. The engineer opens a saved shop in Apple Maps or Google Maps and brings up the cached list at the counter.

When the shop stocks 608-ZZ instead of 608-2RS, the engineer opens the original requirement, attaches a photo, and asks the Codex session bound to the drivetrain project. The conversation carries the part and project references. The agent can explain what to verify, request a measurement, or propose a revision. The engineer reviews the revision and records the part actually purchased. Either action can happen separately. When the changed BOM requires two more bearings, the list shows the revised remaining demand while preserving the four already purchased.

The return path matters too. A working agent can flag an unresolved measurement or decision on the phone. The engineer replies in the same project session and can see the resulting change when it is applied. A message claiming work was done and a server-confirmed change are displayed as separate events.

## Draft v1 scope

| Area | First release |
| --- | --- |
| Workspace | One engineer account, multiple projects, mechanical and electronic parts, BOM lines with units and typed specs, CSV seed/import and export, project activity and reversible corrections. Capture source references such as a CAD file, PCB refdes, datasheet, calculation, commit, or supplier URL. |
| Buying and inventory | A cross-project missing list with a project breakdown, explicit equivalents, simple stock and allocation, manual purchases and deliveries, partial quantities, basic outstanding orders, supplier/location notes, and a price observation when one is entered. |
| Offline iPhone | Cached projects, editable BOMs and supplier records, shopping list, purchases, inventory lookup, local photo capture, and an agent-message outbox. Represent stale data, pending writes, conflicts, and retries in the UI. |
| Engineering agent | One supported Codex workstation setup, continued project threads, text and photo messages, streamed progress, a request-for-input path, approval and decline where supported, and resulting BOM updates. Live turns require a connected phone and reachable agent host. |
| Workspace tools | A small Python CLI and scoped MCP tools use the same API as mobile. v1 tools can read the current workspace and propose a BOM change for review. A general-purpose SDK and hosted integrations can grow from the same contracts. |
| Expedition | Saved shops, per-stop items, a manually ordered run, and next-stop launch in Apple Maps or Google Maps. Include one opt-in nearby reminder and verify its behavior on the target iPhone. |

Automatic substitutions, invoice OCR and suggested reconciliation, barcode-driven intake, route optimization and live stock discovery, supplier recommendation, broader SDK support, Claude Code and other agent providers, CAD and PCB extraction, richer assembly/install tracking, and team permissions follow the first release. Inventory and cash are never inferred from a photo or chat response. A receipt confirms an actual SKU and quantity after review.

## Naming and positioning

Use PartRun as the working product name and `partrun` as the proposed CLI and package name. Package, domain, and trademark availability are open for release. The original discussion favored the P/R monogram direction and noted “Good things take parts” as candidate brand copy. “Engineering on the move” is a positioning line to test.

## Follow-ons and commercial hypotheses

- Ship a separate native Android client after the iPhone field loop is stable. Keep the headless bridge independent of the mobile OS.
- Deepen sourcing with receipt and delivery matching, availability and price observations with dates, confidence cues, and vendor links. Consider shared supplier observations only when people explicitly opt in.
- Give agents richer engineering context through nested assemblies, change history, CAD/PCB fixtures and integrations, and references back to Git and project files. Keep PartRun independent of CorvCAD so other hardware toolchains are first-class.
- Treat robotics builders, independent engineers, makerspaces, university teams, and small hardware teams as discovery cohorts. The source is open: AGPL for the server and app, Apache-2.0 for the CLI. No in-app model or paid tier is required for the first release.

## Inventory foundation

[ADR 0002](decisions/0002-inventory-ledger.md) defines how PartRun keeps purchases intact when projects change offline. Hosted and self-hosted users share the same ledger rules.
