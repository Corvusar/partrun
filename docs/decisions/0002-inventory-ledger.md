# ADR 0002 · PartRun owns the inventory ledger

Accepted 14 December 2026 · PR-03

Use the existing FastAPI service and PostgreSQL database for both hosted and self-hosted deployments. The iPhone keeps its offline projection and pending commands in SQLite. The owner cancelled the InvenTree evaluation. No comparison was run and no adapter is required.

## Why

A purchase can happen offline while an agent proposes a different bill of materials. The physical receipt must survive a change in demand. PartRun needs to commit receipts, stock movements, allocations, command deduplication and the workspace change feed in one database transaction. Keeping these records together lets the server enforce that rule and gives self-hosters one database to back up.

The cost is owning schema migrations, allocation concurrency, reconciliation and audit history. Keep the first implementation small. Use relational tables for current state and an append-only change log for sync and audit. Reads should work without replaying the entire log.

## PR-05 handoff

The [prototype schema](../../server/schema.sql) keys requirements by project name and aggregates purchases by part. The [API](../../server/main.py) already checks purchase retries by account and command ID. Preserve those IDs during migration. Give projects and requirement lines stable IDs, migrate existing purchases to receipts exactly once, and leave ambiguous allocations for review.

Test the [ledger rules](../architecture.md#ledger-and-shopping-projection) against these cases before switching the shopping projection.

| Scenario | Expected result |
| --- | --- |
| Two projects each need two identical bearings. | One row shows four needed. One bearing can satisfy only one unit of demand. |
| Four ordered, two received against that order. | Two incoming and two on hand. The receipt adds stock once. |
| An offline receipt for four meets an approved revision from four to six. | Two remain to buy. An unapproved proposal leaves demand unchanged. Preserve proposer, approver and source revision. |
| The approved replacement is incompatible with the purchased part. | Keep the receipt as free stock and flag allocation for review. |
| Two clients replay the same command concurrently. | One receipt and one change event. Reusing the ID with a different payload returns a conflict. |
