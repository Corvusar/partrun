# Ledger API

[server/ledger.py](../server/ledger.py) implements [ADR 0002](decisions/0002-inventory-ledger.md). Every route needs a session token and reads or writes only that account's workspace. Each account owns one workspace.

| Route | Returns |
| --- | --- |
| `GET /v1/snapshot` | Parts, projects, demand, proposals, orders, receipts, stock movements, allocations, build plans and step progress, and per-line balances, with the cursor they were read at. |
| `GET /v1/changes?after=N&limit=100` | Events after cursor `N`, oldest first, at most 200. `head` is the newest cursor. A cursor from the future returns `409 cursor_ahead`, and the client should fetch a new snapshot. |
| `POST /v1/commands` | The event the command produced. |
| `GET /v1/session` | Who the token belongs to: role, name and expiry. `DELETE` revokes it. |
| `GET`, `POST /v1/agents`, `DELETE /v1/agents/ID` | Engineer only. Lists, creates and revokes agent tokens, one per connected computer. An account can have 20. Sending the computer's last token as `previous` renews its entry. |
| `/v1/computers` | Connecting computers with a code, and their messages switch. See the [CLI guide](cli.md#connecting-a-computer). |
| `GET /v1/export` | The snapshot and every event, as a download. |
| `GET /v1/workspace`, `POST /v1/purchases` | The shape the first iPhone prototype uses. Quantities are integers. A purchase here is an untargeted `receive`. |

## Commands

Every command has a client-generated UUID `id` and an optional HTTPS `source` link. Quantities are whole numbers sent as strings.

| `type` | Fields | Effect |
| --- | --- | --- |
| `project` | `name` | Creates a project with the command ID. Agents may send it. Names must be unique within the account, ignoring case. |
| `renameProject` | `projectID`, `name` | Renames a project. The same uniqueness rule applies. |
| `deleteProject` | `projectID` | Ends a project. Its lines drop to zero so their reservations return to free stock and installed pieces stay used up, open orders are cancelled, open proposals are rejected and its agent thread is unbound. Receipts and history stay. The name can be used again. Later commands for it return `409 project_deleted`. |
| `saveShop` | `shopID`, `name`, optional `address`, `latitude` with `longitude`, `note` | Creates a saved shop or replaces its details. A deleted shop returns `409 shop_deleted`. |
| `deleteShop` | `shopID` | Removes the shop and its stop from the run. Purchases are unaffected. |
| `planRun` | `stops`: up to 20 of `{shopID, partIDs, visited}` | Replaces the run. Each shop and each part appears once (`422 duplicate_stop`, `422 part_in_two_stops`). A missing or deleted shop returns `409 shop_missing`, an unknown part `404`. The last plan wins. |
| `addLine` | `projectID`, `quantity`, optional `reference`, either `partID` or `part`, optional `useStock: true` | Adds an approved line at revision 1. A new part and this first line share the command UUID as their stable identifiers in separate collections. With `useStock`, free stock is reserved for the new line in the same transaction, the same way as `useStock`. |
| `editLine` | `lineID`, `baseRevision`, `quantity`, `reference`, optional expected `partID` | Changes the approved quantity and source reference. Zero archives the line. Reservations above the new quantity are released. Installed pieces stay used up, even past the new quantity. |
| `reverse` | `receiptID`, `reason` | Records a full negative offset once and releases reservations. An active order regains the reversed balance. While any of its pieces are installed it returns `409 stock_installed`: put them back first. |
| `propose` | `lineID`, `baseRevision`, `partID`, `quantity`, optional `reference`, `agentRef` | Records a proposed change. Demand stays as it was. |
| `proposeLine` | The fields of `addLine` except `useStock`, optional `agentRef` | Proposes a new line. Once approved, the line and any new part use the proposal's ID. A new part that is already in the catalog becomes a line for that part, by the same rule as below. |
| `approve` | `proposalID` | Applies the proposal if the line is still at its base revision, then reserves free stock for that line before anything goes on the shopping list. When it adds a new part, other open proposals for the same part switch to it: they lose `part` and gain its `partID`, and build plans that named the part by those proposals are updated and gain a revision. The same part means the same number, ignoring case, no differing category or detail, and for printed parts the same name. |
| `reject` | `proposalID` | Closes the proposal. A closed one returns `409 proposal_closed`. |
| `order` | `lineID`, `baseRevision`, `quantity` | Opens an order against one line. |
| `cancel` | `orderID` | Cancels what has not arrived. |
| `receive` | `partID`, `quantity`, optional `orderID`, `lineID`, `lineIDs` or `stockOnly: true`, optional `paid` with `currency` | Adds stock once and allocates it to open demand. Any excess stays free. |
| `addStock` | `part`, `quantity`, optional `paid` with `currency` | Engineer only. Puts pieces of a new part on the shelf, free. The part takes the command's ID. If the catalog already has the same part, by the rule under `approve`, that part gets the stock. |
| `setPaid` | `receiptID`, optional `paid` with `currency` | Engineer only. Records, corrects or, left out, clears what a receipt cost. |
| `setPrice` | `partID`, optional `price`: `{amount, currency, url}` | Replaces a part's estimate for one piece. Agents may send it, but only the engineer can clear it by leaving out `price`. |
| `tagPart` | `partID`, `add`, `remove` | Adds and removes tags, ignoring case. Agents may send it, but `409 engineer_tag` stops them from removing one the engineer set. More than 20 tags on a part returns `422 too_many_tags`. |
| `allocate` | `receiptID`, `lineID`, `baseRevision`, `quantity` | Reserves free stock for a line. |
| `useStock` | `partID`, optional `lineIDs` | Reserves free stock for every line of the part still to buy, oldest lot first and lines in project order. Lots held for review are skipped. With nothing free or nothing short it changes nothing, so a tap queued offline never fails. An unknown part returns `404`. |
| `borrow` | `lineID`, `fromLineID`, `quantity` | Moves another project's reservation of the same part to this line. It moves at most what this line still needs and what the other line holds, so a tap queued offline never fails. The lender's line goes back to buying. The same line returns `422 same_line`, different parts `409 part_mismatch`, a deleted project `409`. |
| `install` | `lineID`, `quantity` | Engineer only. Marks pieces the line has reserved as built in. It takes at most what is reserved, so a tap queued offline never fails. A deleted project returns `409`. |
| `uninstall` | `lineID`, `quantity` | Engineer only. Puts installed pieces back on the shelf, still reserved for the line. It takes at most what is installed. |
| `setBuildPlan` | `projectID`, `baseRevision` (0 for the first), `plan`, optional `agentRef` | Replaces the project's build plan and raises its revision. Agents may send it. Every `partID` in the plan must name a catalog part or a proposal that brings a new part, since approval gives that part the proposal's ID (`422` with `unknown_part` and the first 20 missing). A different revision returns `409 stale_revision`. See [build plans](#build-plans). |
| `markStep` | `projectID`, `step`, optional `done`, `note` | Engineer only. Ticks or notes one step. Left out, either keeps its value. Progress is keyed by the step's ID, outside the plan, so it survives plan revisions and a step that comes back keeps its tick. |

Repeating a command returns its original event. Reusing an ID with different content returns `409 command_id_reused`. An old revision returns `409` with `stale_revision` and the current revision. `agentRef` is what the caller claims. The authenticated `actor` on the event is who made the change. Agent tokens can only send `project`, `propose`, `proposeLine`, `setBuildPlan`, `setPrice` and `tagPart`, so only the engineer can rename or delete a project or plan a run. See [who can do what](cli.md#who-can-do-what).

## Installed parts

An allocation is what a line holds of one receipt. Its `installed` is how many of those pieces are built in. For a line, `reserved` is what is still on the shelf, `installed` is what is used up, and `to_buy = max(0, quantity − reserved − installed − ordered)`. Balances and the workspace's requirements carry both counts. A workspace part's `purchased` is everything received and `installed` is how much of that is used up, so `purchased − installed` is on hand.

Installed pieces belong to the build whatever happens to the BOM. Lowering a quantity, swapping the part or deleting the project never returns them to stock, and `borrow` can't take them. After a swap, installed pieces of the old part don't count toward the new one.

To replay, an allocation's reserved count is `quantity − installed`.

## Prices and tags

Amounts are decimal strings with a point and up to four decimals, and currencies are three capital letters. Nothing converts between currencies.

A part's `price` is an estimate for one piece: `amount`, `currency`, an optional HTTPS `url`, and `at` and `by` from the server. `by` is left out for the engineer. A receipt's `paid` is what the whole receipt cost, with its `currency`. It is always optional, on `receive`, `addStock` and `/v1/purchases`. A requirement's `spent` lists, per currency, the line's share of the paid receipts it holds and how many `pieces` that covers. The rest of the line, `max(0, quantity − pieces)`, is what an estimate still applies to.

A part's `tags` are `{name, by}`. A tag has at most 40 characters and no comma.

`features` in the workspace names what the server can do beyond the first release: `prices`, `tags` and `recovery` ([replacing the recovery key](prototype-release.md#replacing-the-recovery-key)). Clients hide what an older server would refuse.

## Build plans

A printed part is a catalog part with category `printed`. Its demand lines work like any other: free stock, borrowing and per-project counts apply unchanged. Printing is an `order` on the line, so the copies in progress show as incoming, and a finished copy is a `receive` against that order or line.

A project has at most one plan, written whole by its agent. Quantities stay on the lines; the plan describes how to make and assemble them.

| Field | Contents |
| --- | --- |
| `notes` | Up to 2,000 characters for the whole build, such as the printer and bed. |
| `plates` | Up to 100 print jobs: `id`, `name`, `material`, optional `nozzle` (millimetres as a string, such as `"0.6"`), `printer`, `settings` (up to 30 short name and value pairs, shown as written), `grams`, `minutes`, `trial` (a fit test to print first), `notes`, and `items`, each a `partID` with a `quantity`. |
| `parts` | Up to 500 print specs, one per `partID`: optional `material`, `nozzle`, `settings` and `notes` beyond the plate's, and `mesh`, the part's name in the model bundle. |
| `steps` | Up to 500 assembly steps in order: `id`, `phase`, `title`, `detail`, `parts` (printed and bought parts it uses) and `view` (`assembled`, `exploded` or `internals`). |

IDs (`id`, `step`, `mesh`) are 1–64 letters, digits, `_`, `.` or `-`, starting with a letter or digit. Plate, print spec and step IDs must be unique within the plan. `/v1/workspace` lists `builds` for live projects: `projectID`, `revision`, `author`, `plan`, and `progress` keyed by step ID with `done` and `note`.

## Model bundles

`PUT /v1/projects/ID/model` replaces a project's 3D model with a bundle of up to 16 MB, sent as `application/octet-stream` with a `Content-Length`. Agents may upload it, since it changes no demand or stock. It lives outside the ledger, like a relay photo, because it comes from the repository's meshes and is too large for events. The server checks the layout, every offset and every index (`422` with `invalid_bundle`), refuses a larger declared length (`413`) and keeps one bundle per project. `GET` returns it gzipped (`Content-Encoding: gzip`) with its SHA-256 as the `ETag`, and `304` for `If-None-Match`. A deleted project returns `409`, and deleting a project deletes its model. In `/v1/workspace`, a build's `model` gives `sha256`, `size`, `meshes`, `instances`, `author`, `stored` and `kept`, or null.

A bundle is `PRM1`, the manifest's byte length as a little-endian u32, the manifest as UTF-8 JSON padded to a multiple of 4, then the data. Offsets count from the start of the data and are multiples of 4.

| Manifest field | Contents |
| --- | --- |
| `format`, `units`, `up` | `1`, `mm`, `z`. |
| `meshes` | Each `name`, `vertices`, `triangles`, `origin` and `scale` (three numbers each), `box` (min and max X, Y, Z), `positions` (offset of int16 triples, a position being origin + value × scale) and `indices` (offset of u16 or u32 triples, per `indexSize`). Vertices are welded, so normals are the reader's to compute. |
| `instances` | Each copy of a mesh: `mesh`, `name`, `kind` (`printed`, `bought` or `reference`), `part` (a part number or null), `shell` (hidden in the internals view), `transform` (3 × 4 row-major, millimetres) and `explode` (the offset in the exploded view). |

### Model storage

An account can keep 100 MB of models on the server, counted gzipped. The phone downloads each new model by itself and reports it with `PUT /v1/projects/ID/model/kept`. When an upload doesn't fit, the server drops its copy of the oldest models a phone has reported, and the upload's answer names their projects in `freed`. If that isn't enough it changes nothing and returns `413` with `storage_full`.

A dropped copy leaves the model's row, so `stored` is false but the phone still knows its hash and opens its own copy. Downloading it returns `404` with `model_not_stored`. Uploading it again restores it.

| Route | Who | Does |
| --- | --- | --- |
| `GET /v1/storage` | Anyone signed in | `limit`, `used` and each model's size here |
| `PUT /v1/projects/ID/model/kept` | Engineer | `{sha256, kept}`: the phone saved this exact model, or deleted its copy |
| `DELETE /v1/projects/ID/model` | Anyone signed in | Drops the server's copy of one. For an agent, only if `kept`; otherwise `409` with `last_copy` |
| `DELETE /v1/storage/models` | Engineer | Drops them all |

With two phones, `kept` means at least one of them had it when it last reported.

## Receipts that need review

A receipt is never discarded. `review` is true when the part was received for a line that no longer uses it, when no project needs the part, or when an approved part swap released its allocation. Allocating the receipt to a matching line clears the flag.

## Migration and rollback

Startup applies the schema under an advisory lock, then turns prototype requirements and purchases into ledger records once, keeping purchase IDs and timestamps. `POST /v1/purchases` also writes the prototype table, so the previous release still shows those purchases after a rollback. Purchases made during a rollback are imported at the next startup. A `receive` sent to `/v1/commands` is not copied back to the prototype table.

## Tests

`tools/check-ledger.py` needs `DATABASE_URL` to name an empty database called `partrun_test_*`. It refuses any other database.

## iPhone shopping and offline replay

The compact `/v1/workspace` response and the response to `/v1/purchases` share one projection. Each requirement includes a stable `lineID`, `quantity`, `incoming` and `toBuy`. The latter three are integers in this compatibility API. The shopping list sums `toBuy` by canonical part and subtracts only purchases still queued locally. A part's `purchased` is the historical quantity received. It can include free stock or receipts that need review.

At save time the iPhone writes the cached projection and pending purchase in one SQLite statement. It freezes the original `lineIDs` from the displayed part, including when a sheet stays open across a refresh. Before first transmission it persists the attempted flag and disables undo. Retry sends the same UUID, scope and quantity. A successful response replaces the projection and removes the matching command together. An older queue without line IDs still uses untargeted receipt semantics.

For a grouped walk-in purchase, send `lineIDs` on either the purchase route or a `receive` command. Supply 1–128 distinct IDs, without `lineID` or `orderID`. A compatible quantity revision permits allocation against the current outstanding demand of these lines. If an original line is gone, zeroed or changed to a different part, the server keeps the entire receipt as free stock for review. It never silently substitutes another project's line. A part has `needsReview` while any receipt is flagged. The Run row and detail show this status. The iPhone exposes explicit allocation under **Stock and orders**.

## Projects, stock and history

A new `part` carries `code`, `name` and `category` (mechanical, electronic or printed). Optional fields are `spec`, `manufacturer`, `material`, `dimensions`, `package`, `value`, `price` and `tags`. Use whole pieces. Each BOM line carries its own short `reference` for a CAD location, designator, commit or other origin. Reusing an existing part ID across projects gives the buyer one shopping row. A similar code alone never merges two records.

`/v1/workspace` includes projects without lines, and leaves out deleted ones. `proposals` lists open proposals the way the iPhone shows them: project, part code and name, `action` (`add`, `swap`, `remove` or `change`), the current and proposed quantity, the replaced part's code for a swap, `stale` when the BOM changed since the proposal, and `free`, the unreserved stock of the proposed part outside lots held for review, which approval reserves first, and the part's `price`. `shops` lists saved shops by name, and `stops` the run in order. Each part includes metadata, active receipt lots with available quantities and open orders with remaining quantities. Each requirement carries the project ID, revision, reference and reserved amount. A stock-only receipt stays free until the engineer chooses an eligible project line. The database checks both available stock and demand under a workspace lock.

For replay, upsert by collection and ID. The full snapshot and export include the original receipt, positive movement and a separate `receipt_reversals` row with a negative quantity and reason. Exclude reversed receipts when deriving received quantities for orders and available lots. Keep the original event in the audit trail. Receipt corrections restore an order's unreceived balance unless it was cancelled. A mistaken quantity is corrected by reversing the receipt and recording the correct amount.

Upgrade the server first. The PR-07 migration adds metadata, references, reversal records and a view of active receipts. After a reversal, old server code can misstate inventory. Roll forward with compatible code or restore a coordinated backup in a maintenance window. A direct downgrade after new writes is unsafe.
