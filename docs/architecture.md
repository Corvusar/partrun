# System design

The [native prototype](prototype-release.md) uses PostgreSQL for the hosted and self-hosted API and SQLite for the iPhone cache and purchase outbox. It starts with account access and the purchase loop. This document also describes later capabilities that have yet to land.

## Components and initial stack

| Boundary | v1 proposal |
| --- | --- |
| iPhone | Swift, SwiftUI, structured concurrency, SQLite, URLSession, and Keychain. Persist cached state and outbound commands together. Native camera, location and notification features follow the buying slice. |
| Workspace API | A modular FastAPI service with PostgreSQL, schema migrations, a versioned OpenAPI contract, and explicit domain transactions. Keep the job queue and change feed in PostgreSQL initially. |
| Streaming and attachments | REST for commands, snapshots and resumable deltas, SSE for foreground updates, an outbound HTTPS long poll for the [workstation relay](relay.md), APNs for actionable updates, and private S3-compatible object storage for explicitly shared photos. |
| Agent tooling | A headless bridge running on the opted-in workstation, a small Python/Typer CLI, and a scoped FastMCP adapter. Use one API and one policy for the app, CLI and MCP. |
| Deployment | Local containers for backend and fixtures. One hosted test environment with separate credentials. A Mac or macOS CI runner for Xcode builds and a physical iPhone for background, camera, maps and notification tests. |

```mermaid
flowchart LR
    Phone["iPhone app and SQLite outbox"] <-->|"Commands, deltas, live events"| API["Workspace API"]
    Tools["CLI and scoped MCP tools"] -->|"Same workspace API"| API
    API --> DB[("PostgreSQL ledger and change feed")]
    API --> Photos[("Private photo storage")]
    API -->|"Notification with opaque IDs"| Push["APNs"]
    Push --> Phone
    Bridge["Paired workstation bridge"] <-->|"Outbound authenticated connection"| API
    Bridge <-->|"Local App Server protocol"| Codex["Project-bound Codex thread"]
    Codex --> Project["Approved local project files and tools"]
```

Use one FastAPI service and a [PartRun-owned PostgreSQL ledger](decisions/0002-inventory-ledger.md) for hosted and self-hosted deployments. SQLite holds the offline iPhone cache and outbox.

## Ledger and shopping projection

| Record | Meaning |
| --- | --- |
| Part and approved equivalent | Canonical ID, variant, typed specs and base unit. Alternatives require an explicit equivalence or per-line substitution approval. |
| Requirement and change proposal | Stable line ID, project, quantity, record version, approval state, actor and source references. Proposals carry a base version and diff. Only approved requirements enter the shopping view. |
| Order and receipt | Order lines reserve incoming supply for a requirement. Receipts record what arrived or was bought, including the actual part, amount, and optional vendor, price and currency. A walk-in purchase is a receipt against on-hand stock, with no open order to close. |
| Stock movement and allocation | Receiving creates stock once. Allocation reserves stock against one requirement. Installing converts reserved pieces to used-up ones, which stay with the requirement and leave what is on hand. Putting them back reverses it. See [installed parts](ledger-api.md#installed-parts). |
| Activity and audit | Record actor, origin device or agent, command ID, timestamp, reason and links to changed records. Corrections use compensating events and retain the original receipt. |

For each approved line, `to buy = max(0, required − installed − reserved on hand − allocated open-order remainder)`. Represent reserved, installed and incoming quantities as disjoint buckets. Count free stock once and offer it as an explicit allocation before purchase. A receipt against an order converts incoming allocation to on-hand allocation in the same transaction. Cap the applied allocation at the outstanding demand and leave any excess in free stock. Derive “To buy,” “Incoming” and “On hand” from these records. Use exact decimals in normalized units and optional currency amounts. Decimal wire values are strings.

Group rows across projects by canonical part, approved variant and normalized unit, and show each project's demand and allocation. A substitute purchased for one project does not silently clear another project's target. Include archived-line, partial receipt, cancellation, excess purchase and equivalent-part fixtures. Use the same fixtures in Swift and API tests.

### Example

An agent revises the approved bearing quantity from four to six while the phone is offline. The engineer records four actually bought. Once the phone reconnects, the receipt creates four units on hand and allocates them to the compatible requirement. The projection reads **six required, four purchased and allocated, two to buy**. If the requirement changed to an incompatible SKU, record the purchase as free stock with an allocation review. Preserve the physical purchase either way.

## Offline sync and concurrency

1. On first sign-in, fetch a consistent snapshot and associated cursor. After onboarding, read the cache immediately on launch. Save each local edit, command ID, base version, and optimistic projection in one SQLite write. Store photo bytes in a protected local file before committing an outbox reference.
2. After reconnect or foreground resume, refresh credentials, fetch deltas, and review locally held actions whose context changed. Replay ordered commands per dependency chain. Independently retry safe requests with backoff. The server scopes idempotency keys to workspace and command, checks the payload hash, and commits the domain effect and change event together.
3. Pull subsequent events by monotonic workspace cursor and commit data and cursor together. Stream updates as hints to catch up. Recover gaps from the feed and expired cursors from a fresh snapshot while retaining pending local commands. Remove optimistic changes after canonical confirmation or expose a review state.
4. Reject simultaneous edits to the same descriptive field with a version conflict and preserve the user's draft. Append compatible receipts independently of requirement edits. Where stock or line status changed, preserve valid receipt facts and hold allocation for review. Guard stock and allocation totals transactionally. “Needs review” exposes server and local values and a retry or discard choice. Background work is best effort, with durable recovery on open. [Apple background execution strategies](https://developer.apple.com/documentation/backgroundtasks/choosing-background-strategies-for-your-app)

The workspace API serves `GET /v1/snapshot`, `GET /v1/changes?after=`, `POST /v1/commands` and `GET /v1/export`. See the [ledger API](ledger-api.md). `GET /v1/stream` and authenticated attachment upload/finalization are still proposed. Use machine-readable error and conflict codes. Streaming events include durable message or domain identifiers so reconnects never synthesize new approvals, purchases or tasks.

## Engineering agent and workspace tools

The shared ChatGPT thread specifically proposed **Codex App Server** for thread continuity. Use the **Linux desktop app** as the initial operator setup and test with a saved, desktop-originated Codex thread on this workstation. The bridge should use the documented App Server protocol via local stdio as the first implementation candidate. Apple hardware is required for iOS builds and device testing, independently of the agent host. [Codex App Server](https://learn.chatgpt.com/docs/app-server) · [ChatGPT desktop app for Linux](https://learn.chatgpt.com/docs/linux/linux-app)

App Server documents stored-thread resume, streamed updates, image inputs, active-turn steering and approvals. The [Linux handoff test](codex-handoff.md) proved same-thread recovery, image input and command denial on 0.177.3. An idle desktop can retain the writer. Require explicit release before a separate bridge resumes the thread.

| Case | Behavior to prove |
| --- | --- |
| Existing, idle thread | Select the desktop thread from an authorized project, resume the same thread ID, and see the mobile turn and its answer in the desktop history. |
| Existing, active thread | Deliver follow-up input into that active turn only through a supported shared runtime and matching turn ID. Where attachment to the live runtime is unsupported, show “Waiting for current turn” and resume the same saved thread after the writer releases it. |
| Host down or delivery uncertain | Show “Workstation offline” or “Checking delivery.” Persist the instruction and explicitly reconcile history before retrying an ambiguous dispatch. A stale approval expires and requires a fresh action. |

OpenAI's mobile **Codex / Remote** is a first-party reference for the interaction, with macOS and Windows documented as direct desktop hosts. **ChatGPT Apps SDK** is a separate integration path for an MCP-backed workspace surface inside ChatGPT. Plan neither as a dependency of PartRun's Swift chat. Keep cross-process steering disabled until shared runtime access is proven. [OpenAI remote connections guide](https://learn.chatgpt.com/docs/remote-connections) · [ChatGPT Apps overview](https://learn.chatgpt.com/use-cases/chatgpt-apps)

The [workstation relay](relay.md) implements pairing, binding, delivery records and revocation. A user connects one computer using a single-use, expiring code, confirms the workspace on it, turns on messages for it in the app, and binds an allowlisted project and thread. The bridge keeps a durable delivery record keyed by command ID and thread. It streams user-visible messages, action status, safe diffs and structured questions. For proactive questions, offer a scoped PartRun tool for `request_field_input` and carry the response back to the bound thread. A reply tied to an expired request remains a draft. PartRun BOM changes use a first-class proposal and revision check. A shell or file approval follows Codex policy and supports only explicitly mapped, one-time decisions in v1.

CLI and MCP begin with read project/BOM, missing parts, current inventory, preview diff and create a BOM proposal. The CLI offers the human an explicit apply action with the appropriate role and revision check. See the [CLI, MCP and skill guide](cli.md). The agent identity can propose, and the engineer applies; command and agent action attribution appear in the activity feed. A session may be asked to continue development after a purchase, with its existing file and execution policy enforced by its host. PartRun records the physical purchase from the purchase workflow and can reference the saved receipt when sending a message.

## Access and privacy

- Use a generated server-scoped recovery key to exchange for a revocable API session over HTTPS. Store only credential digests server-side and keep the active session in Keychain. The engineer can [replace the recovery key](prototype-release.md#replacing-the-recovery-key), which ends all other access at once. See the [account design](prototype-release.md#account-access). Bridge credentials are scoped to their own host and bindings ([relay](relay.md#credentials)). Authorize each API, stream, upload, approval and deep link against the workspace. Open outbound TLS from the workstation and keep App Server private.
- Keep workstation credentials, full project files and raw tool output local. Sync selected, user-visible conversation content and safe summaries. Keep private objects behind authorized, expiring URLs. Validate image type and size, strip location metadata, and make pending uploads deletable. Define retention and deletion before beta.
- Avoid chat contents, photos, exact locations, tokens and command output in telemetry. Log item IDs, status classes and timings. Notifications use opaque references and generic copy by default. The proximity reminder uses one explicitly saved region on-device, with an off switch and location permission requested at setup time.
- Release blocks on workspace isolation, replay safety, bridge revocation, stale approval rejection and recovery from host restarts. Use the field fixtures and gate in the [development plan](development-plan.md).
