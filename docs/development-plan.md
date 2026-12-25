# Development plan

The first release proves three things together on an iPhone. A purchase survives a dead zone, a message reaches the same engineering thread used at the desk, and the engineer can continue to the next physical stop. The platform decision and the three Expedition features are confirmed. Stack choices, the app's proposed navigation, and Linux desktop session handoff details can be tested and revised.

## Milestones

| Milestone | Delivery sequence | Exit evidence |
| --- | --- | --- |
| **M0 · Prove the risks** | Establish an Xcode/device path, try a saved Codex desktop thread on Linux, choose the inventory ledger, and walk through the UX with a seeded workspace. Run the Codex and ledger work in parallel. | One native build on a phone, a recorded desktop-originated thread probe, a backend decision, and observed feedback on the purchase and agent flows. |
| **M1 · Offline buying** | Ship a narrow ledger/API slice, then the phone outbox, then the rest of the basic workspace. Demonstrate two projects and one partial purchase before broadening the data model. | Airplane mode, app termination, parallel requirement edits and repeated replay preserve the receipt and pull the correct remaining count. |
| **M2 · Same-agent field loop** | Pair the workstation, stream a real turn, then integrate photo, input requests and approvals. Add the CLI/MCP proposal path in parallel once the API is stable. | An iPhone sends a photo into the supported existing Codex thread and the agent asks a follow-up before producing a reviewed BOM change. The result appears in Run. |
| **M3 · Expedition and field beta** | Add saved shops, next-stop maps and the single proximity reminder. Exercise all three workflows in a real outing before opening TestFlight beyond the first users. | Both map providers open the saved stop, the reminder works on the target device with permission, and the core loop meets the release gates. |
| **After v1 · Native Android and deeper sourcing** | Plan Kotlin/Compose parity against the tested API and state fixtures. Prioritize automation based on field use. | Separate scope and release criteria set after iPhone beta evidence. |

For planning, reserve the first week for the high-risk probes and a counter-flow walkthrough. Estimate delivery after those results identify the supported Linux session handoff and confirm access to a Mac, signing and devices. M1 and the bridge infrastructure can overlap. Freeze sync and agent event contracts before adding a second mobile platform.

## Work items and dependencies

The maintainers track status and ownership under these IDs on their own board. Decisions, contracts and acceptance fixtures stay in this repository.

| ID | Work item | Milestone | Depends on | Acceptance |
| --- | --- | --- | --- | --- |
| PR-01 | Bootstrap native iPhone and build pipeline | M0 | — | Prepare the development Mac, generate the shared SwiftUI target, build and launch it on the iOS simulator, and produce a verified unsigned arm64 IPA for development with LiveContainer. The deployment floor was iOS 17 for the prototype and is iOS 18 from Build 4. |
| PR-02 | Prove Linux desktop Codex session handoff | M0 | — | Resume a representative desktop-originated thread with its project context using documented App Server behavior. Record a text and image round trip, confirmation path, runtime ownership and reconnect. Prove active steering or document the same-thread wait/resume behavior and its cost. |
| PR-03 | Choose the inventory ledger | M0 | — | Record ownership, tradeoffs and replay fixtures. [ADR 0002](decisions/0002-inventory-ledger.md) accepted. |
| PR-04 | Prototype and validate the iPhone field flow | M0 | — | Research and document Apple HIG before UX work. Use keyed theme values and English-only localization keys. Walk through Run, partial purchase, part photo chat, review and next stop with a representative builder. Record timing and observations in the UX proposal. |
| PR-05 | Implement the workspace ledger and sync API | M1 | PR-03 | Add fixtures for requirements, revisions, stock, allocations, orders and receipts. Version snapshots and change feeds. Identical retries apply once, conflicts are explicit, and actors and source links survive export. |
| PR-06 | Ship the offline shopping and purchase slice | M1 | PR-01, PR-04, PR-05 | The same part aggregates across two projects. Persist a partial purchase through airplane mode and force-quit. A simultaneous approved 4 → 6 revision converges to six required, four bought and two remaining. |
| PR-07 | Add projects, BOM editing, stock and partial deliveries | M1 | PR-05, PR-06 | Create or import a project, edit a BOM offline, inspect stock, allocate once across projects, and receive part of an order without counting ordered and received quantities twice. Support CSV export and a compensating correction. |
| PR-08 | Implement workstation pairing and the agent relay | M2 | PR-02, PR-05 | Pair and revoke an allowlisted Linux project host. Bind one thread, stream safe progress, recover after disconnect, and reconcile uncertain dispatches without starting a duplicate turn. |
| PR-09 | Ship project chat, photos and agent decisions | M2 | PR-06, PR-08 | Ask the bound agent from a part with a photo. Show queued versus delivered state, receive a structured question or approval, and review the resulting BOM change. Test denial, expiry and thread mismatch. |
| PR-10 | Add CLI and scoped MCP workspace tools | M2 | PR-05 | List project demand and stock, preview a diff, and propose a change from developer tooling. Human apply uses revision checks. Server attribution and permission tests cover CLI, MCP and mobile. |
| PR-11 | Build Expedition and next-stop navigation | M3 | PR-04, PR-06 | Save shops, assign items to an ordered run, check the cached itinerary offline, and open a next stop in Apple Maps and Google Maps without losing run state. |
| PR-12 | Add the single nearby reminder | M3 | PR-11 | Register one opt-in region and deep-link to the relevant saved stop. Verify on-device background behavior, permission denial, cooldown and the off switch. |
| PR-13 | Run the field trial and gate TestFlight | M3 | PR-07, PR-09, PR-10, PR-11, PR-12 | Complete a real hardware run, gather opt-in reliability metrics, pass the release matrix, and publish a signed TestFlight build once distribution access is available. |
| PR-14 | Plan the native Android client | After v1 | PR-13 | Draft Kotlin/Compose parity from the stable API, fixture suite and iPhone field evidence. |
| PR-15 | Prioritize the sourcing and integrations backlog | After v1 | PR-13 | Use field evidence to rank receipt OCR, barcode intake, route optimization, supplier intelligence, additional agents, CAD/PCB integration and team features. |

## Fixtures and release gates

- **Local reliability.** Run snapshot migration, invalid cursor recovery, delayed and duplicate command replay, simultaneous project edits, force-quit between receipt and acknowledgement, and an interrupted photo upload. Test with two devices or independent client fixtures. No lost or duplicate receipts in the replay suite or first field run. As a proposed performance target, show the cached Run within two seconds of launch on the oldest supported test device.
- **Ledger correctness.** Include a partial delivery, existing free stock, multiple projects competing for one stock pool, different units and lookalike variants, excess purchases, an archived target, and a correction linked to its source. The list and audit log must explain the result. Start from a two-project seed with bearings, fasteners and electronics, two saved stops and at least one pending shipment.
- **Agent continuity.** Confirm project and thread identity on phone and desktop. Test host sleeping, reconnect, duplicate send, expired approval, revoked pairing, unavailable camera, and queued action with changed context. The engineer distinguishes offline and host-offline states at a glance. The system sends no second turn when delivery is uncertain.
- **Phones and privacy.** Exercise Dynamic Type, VoiceOver, small-screen layout, outdoor readability and locale formatting. Use both map providers and permission denial on a physical phone. Validate authorization on API, deltas, notifications, photos and approval routes. Set photo retention and deletion and verify sign-out/cache handling. Measure delivery and sync without collecting message, photo, location or command content.
- **Field evidence.** Complete one run with at least two projects and two stops. Capture a part photo for the agent, record a partial purchase offline, observe a queued or live field question, and verify the changed shopping list after reconnect. Record blockers in their board cards and rerun the affected workflow before widening TestFlight.

## Open decisions

| Decision | Working assumption | When to decide |
| --- | --- | --- |
| iOS release signing | Development builds target iOS 18+ and use an unsigned arm64 IPA. Physical LiveContainer validation and Apple team ownership for signed distribution are release checks. | PR-13 |
| Linux App Server ownership | [PR-02 verified saved-thread handoff](codex-handoff.md) on App Server 0.177.3. PR-08 must wait for writer release and reconcile pending turns. Cross-process steering remains unverified. | PR-02 |
| Backend and local storage | Use FastAPI and PostgreSQL for the ledger and SQLite for the iPhone cache and outbox. | PR-03 and PR-06 |
| Hosting and privacy | A test deployment with managed identity, isolated objects, and upload retention to be selected before attaching real photos. | PR-08 and PR-09 |
| Brand and distribution | PartRun is the working name. Identify approved icon direction, signing owner and beta audience before distribution. | PR-04 and PR-13 |
