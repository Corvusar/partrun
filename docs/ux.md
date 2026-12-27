# iPhone UX proposal

Open the [interactive prototype](partrun-prototype.html) in a browser. Use the appearance menu to try Light, Dark, or your system setting. The HTML runs locally and simulates connectivity, Codex, and map handoff with sample data.

Follow the [HIG research, design tokens, and English localization contract](ios-design.md) before changing the UX or its implementation.

The primary job is to answer “What should I get before I leave this shop?” The app opens quickly to the cached answer. The engineer can record a purchase or ask the project agent from the relevant part, then return to the same place in the list.

## Navigation

Use a native tab bar with five destinations. Keep each tab's navigation stack and the current shopping filter intact.

| Tab | Contents and primary action |
| --- | --- |
| **Run** | Cross-project shopping list. Open a part, record a purchase, or enter Expedition. When a run is active, show the current stop, outstanding items and a next-stop action. |
| **Projects** | Project list → Parts, and for a project with something to print or build also Print, Assemble and Model. The parts page starts with what the project costs. Edit a requirement, review a proposed revision, and inspect receipts, allocations and corrections. Search by part number, supplier or project. |
| **Inventory** | The parts on hand, printed ones too: how many, which project has them, and what is free. Parts nobody has yet are left out unless asked for. Narrow it by category or tag. Add stock no project asked for. |
| **Agent** | Bound project sessions, outstanding questions and proposed BOM changes. Continue text/photo chat, inspect progress, answer a question, allow or decline a command once, and apply or keep a proposed change. Part detail opens the conversation with the part as context. |
| **Settings** | Account, showing prices, sync issues, connected computers, map preference, location reminder, attachment management and workspace export. |

First launch offers sample workspace or sign-in. A signed-in user can create or import their first project and reach Run before connecting a computer. Connect one from Agent or Settings when ready. One code gives its CLI and agents access to the workspace. Messages stay off for a computer until the user turns them on. Show camera, notifications and location prompts after the user chooses the corresponding action.

## Field journey

```mermaid
flowchart LR
    A["Open Run and choose a saved stop"] --> B["See what to buy at that stop"]
    B --> C{"Correct part available?"}
    C -->|Yes| D["Record actual quantity and shop"]
    C -->|Alternative| E["Open part and ask its named project agent"]
    E --> F["Attach photo and send or queue"]
    F --> G["Read answer and review any proposed change"]
    G --> D
    D --> H["Check remaining quantities and continue the run"]
    H --> I["Open next stop in Apple Maps or Google Maps"]
```

### Run and purchase

```text
Run                                 Activity
All active projects
Offline · Last synced 10:42

Next stop
Karaköy Bearings                            →

To buy                             All stops ⌄

608-2RS                            4   [Record]
Sealed bearing
M5 × 25                            8   [Record]
Socket head bolt
```

```text
Record purchase                          Cancel
608-2RS sealed bearing
Quantity [ − ] [ 4 ] [ + ]     each
Shop       Karaköy Bearings   Change
Allocate   Robot V2 (3) · CNC Prototype (1)
Price      Optional                    TRY

[ Save purchase ]
```

Put the part number, part type and quantity in the shopping row. One tap reveals exact specs, units and project allocations. The list can switch between all stops and the current stop without opening the itinerary. Keep the same buying and recording actions across both views. Distinguish **To buy**, **Incoming**, **On hand**, and **Saved on this iPhone** by text. When the current stop is complete, offer a route to the full list. Show estimated cost when data supports it, label partial sums, and show currencies separately. Format TRY with the device locale.

Record opens a quantity sheet with the remaining number prefilled and editable. Optional shop and price can be added in the same sheet, and a substitute requires selection of the actual SKU. Save with one confirmation and return focus to the originating row. Offline success says “Saved on this iPhone · 1 pending.” The short undo affordance removes an unsent local operation or opens a correction for a recorded event. Recent purchases stay inspectable even after a row disappears from the missing list.

### Part detail, Agent and decisions

```text
‹ Run                            608-2RS
4 to buy across 2 projects
Robot V2 · 3      CNC Prototype · 1
8 × 22 × 7 mm · 2RS seal
[ Record purchase ]   [ Ask agent ]

Robot V2 · Codex
Connected to Linux workstation
Context      608-2RS · Drivetrain

You   Will this one fit? [photo]
Codex  I can read “608-ZZ”. Is this for the
       indoor prototype or outdoor build?

[ Indoor prototype ] [ Outdoor build ]
[ Reply…                              ]
```

- When a row covers multiple projects, choose which agent gets the question before sending. Keep the selected project, part and optional photo visible above the composer. The user can attach, replace or remove the photo before sending. Strip location metadata. Provide text-only and manual spec entry paths if camera access is unavailable.
- Show delivery and liveness separately. Use **Queued on this iPhone**, **Waiting for workstation**, **Waiting for current turn**, **Sending**, **Sent**, **Agent working**, and **Checking delivery** as appropriate. An expired or changed queued request shows a review action. Consequential instructions queued offline ask for confirmation if the original context changed.
- For an agent question, show the project, question, and answer controls, including “I need to check” when appropriate. Distinguish an engineering answer from an execution approval. Render a BOM diff with before and after quantities, reason, affected projects and explicit **Apply change** and **Keep current** actions. Show Codex execution requests with action, scope, expiration, and **Allow once** or **Decline**. Stale links show the current request state.
- When requirements change during a run, update the list with a visible change cue and a compact activity item. Keep the current stop and the engineer's scroll position. Show “2 bearings added · Robot V2” with a link to the underlying revision. Prompt for review when the change affects a stop or makes a queued allocation incompatible. Leave the user's stop order in place until they change it.

### Expedition and nearby reminder

The Run header opens an ordered list of saved shops with address, project items, last availability observation when available, and **Navigate to next stop**. Let the user assign or move items between stops, reorder stops, and mark a stop visited. Show the checklist and address offline. Offer **Open in Apple Maps**, **Open in Google Maps**, and **Copy address**. Hand off one destination at a time. Navigation and maps availability depend on the chosen provider, so the cached itinerary remains the fallback. [Apple Maps launch](https://developer.apple.com/documentation/mapkit/mkmapitem/openinmaps(launchoptions:)) · [Google Maps URLs](https://developers.google.com/maps/documentation/urls/get-started)

From a saved shop or district, offer “Remind me nearby.” Explain what the single reminder uses before the system prompt. Show the configured place and an off switch. Trigger a reminder only if the cached workspace has outstanding relevant items and its cooldown allows it. Deep-link to that stop or run. Provide a stale-list cue on arrival, and keep Run functional after denial or dismissal. [Apple region monitoring](https://developer.apple.com/documentation/corelocation/monitoring-the-user-s-proximity-to-geographic-regions)

## Visual direction and accessibility

Use a cool neutral palette for an engineering workspace. Soft slate panels and blue actions carry the visual identity. Use blue on actions and selected context, and green or amber with explicit text on status. Let system appearance lead and offer Light and Dark overrides.

| Role | Light | Dark |
| --- | --- | --- |
| App background | Porcelain `#FBFCFE` | Ink slate `#151D2A` |
| Main text | Deep navy `#19243A` | Cool white `#F0F4FD` |
| Primary action | Cobalt `#2E50CC` | Periwinkle `#ADC0FF` |
| Secondary text | Slate `#53627B` | Mist `#B3C0D7` |

Use system typography, tabular quantities, open rows and hairline separators. Reserve the largest figures for the count the engineer needs to buy and the quantities that change in a BOM review. Give the next shop the primary visual emphasis on Run. Routine sync stays quiet. Offline state and pending writes surface in the main view when they affect what the engineer can do.

The prototype uses plain PartRun text. The product mark and app icon are owner-led.

Use 44-point minimum touch targets, Dynamic Type up to accessibility sizes, VoiceOver reading order and quantity announcements, discernible focus, and Reduce Motion support. Test one-handed use, outdoor glare, keyboard and VoiceOver navigation, light/dark appearance and English and Turkish formatting. Keep initial UI strings ready for localization. [Apple accessibility guidance](https://developer.apple.com/design/human-interface-guidelines/accessibility)

## Prototype checks

| Job to test | Proposed pass |
| --- | --- |
| Open an already synced workspace in airplane mode | Find the next shop, exact bearing spec and remaining quantity without a loading blocker. |
| Record a partial purchase at the counter | Reach the purchase sheet directly from the row. Save four of six accurately in under 15 seconds on a repeat attempt. |
| Ask whether a photographed part will work | Choose the intended project from an aggregated row, attach evidence, and correctly identify whether the request reached the host. |
| Respond to an agent decision | State the affected project and consequence before approving. An expired notification leads to the current status. |
| Continue to a different shop | Open either map provider from the itinerary, then return to the same stop and checklist. A denied reminder permission leaves the run usable. |
| Recover a conflict | Identify the saved receipt and affected allocation, then resolve it without re-entering the purchase. |
