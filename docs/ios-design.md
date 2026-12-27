# iPhone design and localization

Use this document as the source of truth for implementing [the iPhone UX proposal](ux.md). The browser prototype is an editable demonstration of that proposal. The native SwiftUI implementation owns the shipping UI.

## HIG research before UX work

Read the relevant current sections of Apple's Human Interface Guidelines before designing or implementing a UX change. Add a brief entry here or in a linked feature design with the date, affected screens, primary Apple links, the interaction decisions they informed, and the cases that need on-device validation. For any deliberate departure, record the user benefit and how to test it. Link the research from the board card or PR.

### Assembly view transitions · 27 December 2026

Following Apple’s [Motion guidance](https://developer.apple.com/design/human-interface-guidelines/motion), retain the spatial relationship between the assembled and exploded views and respect Reduce Motion. Inside changes shell visibility without changing the assembled positions. Avoid restarting animations and changing materials on unaffected pieces. Preserve the user’s camera after a manual orbit.

On the physical iPhone, compare the first and repeated Exploded → Inside → Assembled transitions with the same 60-plus-piece plane. Record hitches and CPU/GPU time in Instruments, then check fast reversals, hidden shells, part selection, dark appearance and Reduce Motion. Simulator color captures alone cannot establish device performance.

### iPhone 17 capture review · 27 December 2026

Apple’s [Typography](https://developer.apple.com/design/human-interface-guidelines/typography) and [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) guidance favors preserving important text and adjusting the layout as type grows. Balance long counter identifiers across two lines when they fit, keeping the exact code for VoiceOver and allowing longer codes to wrap freely. Let print settings wrap when their chips exceed the available width. Keep the recovery warnings before the secure field in the [scroll view](https://developer.apple.com/design/human-interface-guidelines/scroll-views) and exercise scrolling to that field at accessibility sizes.

Validate the 18-character capacitor code, narrow widths, print settings and recovery with large text and VoiceOver. On a physical phone check [color](https://developer.apple.com/design/human-interface-guidelines/color) after returning from part detail, clearing selection, orbiting and tapping another piece. The simulator lost the blue materials after navigation.

### Offline shopping · 14 December 2026

For PR-06, Apple’s [Feedback guidance](https://developer.apple.com/design/human-interface-guidelines/feedback) favors status near the affected content when no interruption is needed. Keep the purchase saved. Mark the affected Run row with a symbol and “Needs review”, then explain in part detail that stock is safe and assignment needs checking. Count incoming orders as covered, and label them separately from purchased stock. Check long labels, VoiceOver order, offline relaunch and reconnection on a physical phone.

### Baseline review · 14 December 2026

| Topic | PartRun decision and check |
| --- | --- |
| Top-level navigation | Use a native tab bar for Run, Projects, Agent, and Settings. Give tabs labels and retain their view state. Put actions like Record and Navigate inside their screens. Verify that returning from Expedition or Agent restores the previous shopping list and scope. [Apple Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars) |
| Scoped tasks and decisions | Use one purchase sheet with a clear cancel path and an explicit save. Show old/new quantities and the affected project before applying an agent proposal. Test cancellation, an expired decision and a pending receipt with VoiceOver focus restored to the parent. [Apple Sheets](https://developer.apple.com/design/human-interface-guidelines/sheets) · [Apple Modality](https://developer.apple.com/design/human-interface-guidelines/modality) |
| Color and appearance | Let native iOS artwork and surfaces follow the system appearance. Provide paired light/dark colors and verify increased-contrast behavior. Pair state colors with a text label or symbol. The prototype's appearance picker is a review control for side-by-side testing. [Apple Dark Mode](https://developer.apple.com/design/human-interface-guidelines/dark-mode) · [Apple Color](https://developer.apple.com/design/human-interface-guidelines/color) |
| Accessibility and reading order | Use Dynamic Type and a 44-point project target for tap areas. Label the receipt control and its part, make quantity and sync status accessible, and ensure text can wrap at accessibility sizes. Verify the critical field workflows with VoiceOver, Increase Contrast and Reduce Motion. [Apple Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) · [Apple VoiceOver](https://developer.apple.com/design/human-interface-guidelines/voiceover) · [Apple Typography](https://developer.apple.com/design/human-interface-guidelines/typography) |
| Notifications and permissions | Ask for permissions after the action that needs them. Keep the run usable on denial and keep lock-screen details generic by default. Test the nearby reminder and expired agent approval from their deep links. [Apple Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy) · [Apple Notifications](https://developer.apple.com/design/human-interface-guidelines/notifications) |

## Editable design system

### Prototype onboarding review · 14 December 2026

The first screen gives the hosted and self-hosted servers equal access, then presents account creation and recovery. Ask for a server URL only when the custom option is selected. Use a secure field for the recovery key and present the generated key only while the user saves it. Offer an explicit copy action and QR as another representation of the same key. A QR from Photos uses the system picker. Verify clear errors for an unreachable server or wrong key, Dynamic Type on onboarding, and the full recovery flow between two test accounts. [Apple Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding) · [Apple Entering data](https://developer.apple.com/design/human-interface-guidelines/entering-data) · [Apple Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)

### Native field UI · 14 December 2026

Covers every screen in the native app. The quantity left to buy is the control that records a purchase. A ring around it fills as the requirement is met.

| Topic | PartRun decision and check |
| --- | --- |
| Run | One headline, one progress bar, then open rows. The bar title stays small so it doesn't compete. Covered parts stay in their own section. Project scope is a menu in the toolbar. [Lists and tables](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables) · [Typography](https://developer.apple.com/design/human-interface-guidelines/typography) |
| Quantity | Large − and + buttons sit beside an editable number, with shortcuts for 1 and the full amount. A line under it says what saving will do, such as “Leaves 2 to buy”. [Steppers](https://developer.apple.com/design/human-interface-guidelines/steppers) · [Sheets](https://developer.apple.com/design/human-interface-guidelines/sheets) |
| Undo | A purchase waits 6 seconds before it is sent, or 20 with VoiceOver. Undo names the quantity and part. After that, part detail offers Undo until the first send attempt, because the server may hold it from then on. Departure from the HIG's system undo gestures: a visible button works with one hand at a counter. Test that people notice it. [Undo and redo](https://developer.apple.com/design/human-interface-guidelines/undo-and-redo) |
| Status | Sync status sits under the progress bar. Unsent purchases use text, a symbol and the attention color. Saving plays a success haptic. [Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback) · [Playing haptics](https://developer.apple.com/design/human-interface-guidelines/playing-haptics) |
| Show at counter | Full-screen part number, quantity and spec to hold up to a shopkeeper. Always light, and the screen stays awake. Check it in sunlight. |
| Onboarding | The first screen lets people try the ring before an account exists. Hosted and self-hosted stay equally visible. Leaving the recovery key without copying it asks for confirmation. [Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding) |
| Tabs | Run, Projects, Agent and Settings. Agent's badge counts what waits for the engineer. [Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars) |

Checked in the iPhone 17 simulator on iOS 26.2 in light, dark and accessibility extra large text. Still to check on a phone: VoiceOver, Increase Contrast, haptics, one-handed reach, glare, and iOS 17.

- Give design values names that describe the role. Start with `surface.background`, `surface.raised`, `text.primary`, `text.secondary`, `action.primary`, `action.onPrimary`, and status foreground and background pairs. In SwiftUI, define paired native colors in the asset catalog and expose typed references from the design system. Use system semantic colors where they fit. Keep color values out of feature views.
- Keep spacing, type roles and motion settings centralized. Feature views compose native controls and shared patterns such as a part row, purchase sheet, status notice and decision diff. Add a new shared component when a pattern repeats and its behavior is consistent. Keep per-feature state and workflows with the feature.
- Change the HTML prototype's keyed colors in [tokens.css](prototype/tokens.css), layout in [prototype.css](prototype/prototype.css), copy in [en.json](prototype/en.json), and markup and behavior in [page.html](prototype/page.html) and [app.js](prototype/app.js). Regenerate [the standalone preview](partrun-prototype.html) with `python3 tools/build-prototype.py`. Run the same command with `--check` to verify the generated file matches its sources.

## Key-based localization

- English is the only v1 locale. Use `en` as the native Xcode string catalog source language and supply English for every key used by the app. Add other locale catalogs after v1. Device locale still controls number, currency, date and unit formatting.
- Use stable, semantic feature keys such as `run.title`, `purchase.save`, and `sync.offline.pending`. Resolve them at the UI boundary with SwiftUI's localized APIs and pass `LocalizedStringResource` where components accept app-authored copy. Use generated string catalog symbols where available. Preserve a key for wording-only edits. Use a new key when its meaning changes. [Preparing text for translation](https://developer.apple.com/documentation/xcode/preparing-your-apps-text-for-translation) · [Generated localization symbols](https://developer.apple.com/documentation/xcode/using-generated-localizable-symbols-in-your-code)
- Put button labels, accessibility text, permission descriptions, notifications, and user-facing status and errors in string catalogs. Use named or typed inputs, locale-aware formatting, complete sentences, and catalog plural variants. Map machine-readable status and error codes to UI keys. Keep product codes, project names, user text and agent replies as content. [Apple string catalogs](https://developer.apple.com/documentation/xcode/localizing-and-varying-text-with-a-string-catalog)
- Keep English UI strings editable without touching layout or state. Test at least the counter flow with long copy, Dynamic Type, correct singular/plural quantities, and a second region's formatting while the UI remains English. Treat raw key leakage and missing accessibility copy as regressions.

### Project and stock editing · 14 December 2026

Before PR-07 implementation, reviewed Apple’s [Sheets](https://developer.apple.com/design/human-interface-guidelines/sheets) and [Entering data](https://developer.apple.com/design/human-interface-guidelines/entering-data). Keep project actions in Projects and use one native form sheet at a time. Offer existing parts before asking someone to enter codes again. Label quantity and metadata fields, prefill edits, and enable the specific confirmation action only for a valid form. Show the project and stock amount before committing a reservation. Explain the effect of reversing a receipt and preserve its history. Keep unsent edits visible and let the user compare versions. Check long codes, large text, keyboard dismissal, VoiceOver and offline relaunch on device.

### Project rows, refused purchases and empty accounts · 14 December 2026

Reviewed Apple’s [Lists and tables](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables) and [Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback).

- **One row per part.** A project row is a quantity button and a link to the part. Tapping the number edits the requirement, as tapping the number on Run records a purchase. The revision stays in the accessibility label and in conflict review.
- **Say why a command failed.** A form names the actual cause: device storage, an expired session or an unresolved change.
- **Refused purchases step aside.** If the server rejects a purchase, it stays on the iPhone, still counts as bought and no longer blocks later ones. Run points to Projects, where the engineer can try again or remove the record.
- **Empty accounts.** New accounts have no sample data. Run says what will appear there and links to Projects, which offers the first project.

Check on a phone: hitting the quantity button without opening the part, VoiceOver order within the row, and the refused purchase section at large text sizes.

### Agent conversations, project rename and delete · 16 December 2026

For PR-09, reviewed Apple’s [Alerts](https://developer.apple.com/design/human-interface-guidelines/alerts), [Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy) and [Text fields](https://developer.apple.com/design/human-interface-guidelines/text-fields).

- **Delivery apart from progress.** Each message says where it is in plain words: queued on this iPhone, waiting for the workstation, waiting for the current turn, sent, agent working, or checking delivery. Checking delivery explains that the agent may already have it and offers Send again and Cancel.
- **Requests show what is allowed.** An approval shows the command, folder or file names, a countdown and Allow once / Decline. A question shows its options and “I need to check”. Nothing is ever allowed for the session. Answers need a connection, so an offline iPhone never queues one for an agent that may have stopped waiting.
- **Proposed BOM changes compare before and after.** Apply change and Keep current sit side by side while they fit. A stale proposal can only be kept.
- **Permission at the time of need.** The camera is requested only when the engineer chooses Take Photo, with a one-sentence purpose. The photo picker runs outside the app and needs no library access.
- **The composer grows.** A vertical text field grows to six lines. The part context is a removable chip, so the engineer sees what the agent will be told.
- **Delete asks once.** Delete in a row's swipe actions or in the project's menu opens an alert with Cancel and Delete. It says purchases stay in stock and the step can't be undone. Following the alerts guidance, Delete isn't styled destructive, since the engineer just chose it. Rename reuses the project name sheet, prefilled.

Check on a phone: VoiceOver order through a request card, the countdown with large text, the keyboard over a long draft, the camera prompt, and swipe actions with Dynamic Type.

### Expedition · 17 December 2026

For PR-11, reviewed Apple’s [Maps](https://developer.apple.com/design/human-interface-guidelines/maps) and [Lists and tables](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables), MapKit’s [openInMaps](https://developer.apple.com/documentation/mapkit/mkmapitem/openinmaps(launchoptions:)) and [Google Maps URLs](https://developers.google.com/maps/documentation/urls/get-started).

- **Hand off, don't embed.** The app shows no map, so the logo and legal-link rules don't apply. Navigate offers Apple Maps, Google Maps and Copy Address for one destination. Apple Maps gets an `MKMapItem` named after the shop when it has coordinates, otherwise an address search. Google’s `dir/?api=1` link opens the Google Maps app when installed and the web otherwise. Values are percent-encoded strictly, so names like “A & B” and Turkish addresses survive.
- **The run is a list people reorder.** Stops are numbered rows with a disclosure indicator. Edit reorders them. Swipe right marks a stop visited, swipe left removes it. The first unvisited stop is the next stop, shown at the top of Run with its own Navigate menu, in a separate row so its link and menu never share a tap.
- **Run switches scope without opening the itinerary.** The Show menu offers everything, each stop, or each project.
- **Search fills, people decide.** Apple Maps search fills name, address and location. Typing needs no location permission. Every field stays editable, and a shop can be saved offline without search. A shop without coordinates still navigates by name and address.
- **One part, one stop.** Choosing parts for a stop moves them from any other stop, so checklists never count a part twice.

Checked in the iPhone 17 simulator on iOS 26.2. Still to check on a phone: both map apps installed and not installed, return to the same stop after navigation, large text in stop rows, VoiceOver order in the stop list.

### Nearby reminder · 17 December 2026

For PR-12, reviewed Apple’s [Notifications](https://developer.apple.com/design/human-interface-guidelines/notifications), [Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy) and [Requesting access to protected resources](https://developer.apple.com/documentation/uikit/requesting-access-to-protected-resources), with Core Location’s [region monitoring](https://developer.apple.com/documentation/corelocation/monitoring-the-user-s-proximity-to-geographic-regions) and [`UNLocationNotificationTrigger`](https://developer.apple.com/documentation/usernotifications/unlocationnotificationtrigger).

- **Ask in context, once.** Remind Me Nearby appears in a stop’s menu and in the shop editor, only for shops with coordinates. A sheet says what happens and what stays on the phone before iOS shows its notification and location prompts. Turn On is the only button that prompts.
- **When In Use is enough.** iOS watches one region through a location notification trigger, so PartRun never asks for Always and never sees where the engineer is. The region is the shop (150 m) or its district (1 km).
- **One reminder, one switch.** PartRun keeps a single reminder. Choosing another shop says it replaces the current one. Settings shows the place, its reach and an off switch, and stays usable when the reminder is off.
- **Only when it helps.** The reminder is armed only while that stop, or the whole list for a shop not in the run, has parts left to buy. Each sync and each return to the app rechecks. After it fires, PartRun waits 6 hours before arming it again, and Settings says when.
- **Generic text, precise landing.** The notification says “Parts to buy nearby” without listing parts, since it may show on a locked screen. Tapping it opens Run on that stop, or Expedition if the shop is no longer a stop. The stop header shows when the list last synced as the stale-list cue.
- **Denial leaves Run whole.** If either permission is off, the sheet says which one and offers Open Settings. Nothing else in Run changes.

Checked in the iPhone 17 simulator on iOS 26.2: both prompts, the banner after a simulated arrival with the app in the background, the deep link, the resting time and the off switch. Still to check on a phone: delivery after the app is terminated and the phone is locked, real arrival distances for both reaches, and denial from the Settings app.

### Free stock and On Hand · 17 December 2026

For the inventory card, reviewed Apple’s [Lists and tables](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables), [Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons) and [Searching](https://developer.apple.com/design/human-interface-guidelines/searching).

- **Offer stock where the shortage shows.** A Run row with free stock says “7 free in stock” and offers “Use 4”, the most that stock covers there. One tap reserves it and the row moves to Covered, offline too. The button is a separate borderless control beside the row’s link, so a tap never opens the part by mistake. VoiceOver reads “Use 4 from stock for 608-2RS”.
- **One tap, the server's rule.** Use takes the oldest lots first and fills lines in project order, the same way a purchase is shared out. Lots held for review are left for an explicit choice in the part’s Stock screen. Picking a lot or a project stays there too.
- **Stock has its own list.** On Hand sits at the top of Projects whenever anything is in stock, because stock belongs to the account, not to one project. Each part shows what is on hand, what is free and what each project has reserved, including parts no project needs any more. It is searchable and opens the part.
- **Using up stock came later.** See [Installed parts](#installed-parts--25-december-2026).

Checked in the iPhone 17 simulator on iOS 26.2 against a disposable server, which confirmed the oldest lot was used. Still to check on a phone: the Use button with the largest text sizes and VoiceOver order in a Run row.

### Stock first in the BOM · 17 December 2026

For the stock-first card, reviewed Apple’s [Pickers](https://developer.apple.com/design/human-interface-guidelines/pickers), [Toggles](https://developer.apple.com/design/human-interface-guidelines/toggles) and [Writing](https://developer.apple.com/design/human-interface-guidelines/writing).

- **Stock comes first in the picker.** Adding a part lists parts with free stock in an In stock section above Other parts, each with its free count, so the cheapest choice is the first one seen.
- **Reserving is the default, and visible.** With a stocked part chosen, “Reserve from stock” is on and its footer says how many are free and that reserving takes them off the shopping list. Turning it off leaves the line to buy, for a deliberate new purchase.
- **Approval says what stock covers.** A proposal card says “Stock covers 3. Approving reserves them first.” Approval always reserves free stock for the approved line, so an agent’s change never puts parts on the list that are already on the shelf. Agents can’t reserve stock themselves.
- **Agents are told to reuse stock.** The skill and the MCP tool descriptions tell agents to search stock first and reuse an existing part that fits. The CLI preview counts free stock in “to buy after”.

Checked in the iPhone 17 simulator on iOS 26.2 against a disposable server, which confirmed both reservations. Still to check on a phone: a long part list in the picker and the reserve footer at the largest text sizes.

### Borrow reserved stock · 17 December 2026

For the borrow card, reviewed Apple’s [Action sheets](https://developer.apple.com/design/human-interface-guidelines/action-sheets) and [Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons).

- **Only where it means something.** The owner’s rule: Borrow replaces Use when Run shows one project, that project still needs the part, no free stock is left, and another project has some reserved. In the all-projects view, moving stock between projects changes nothing, so Borrow isn't offered there.
- **Say who has it.** The row says “Robot V2 has 3 reserved”, or the total when several projects hold some.
- **Confirm, and name the cost.** Borrow opens an action sheet with one “Take 2 from Robot V2” per project, and the message “That project will need to buy them again.” Unlike Use, taking stock from another project is never one tap.
- **The shortfall moves, visibly.** The lender’s line goes back to buying, so it shows on Run for that project.
- **Use follows the filter.** In one project’s view, Use reserves for that project’s line only.

Checked in the iPhone 17 simulator on iOS 26.2 against a disposable server. Still to check on a phone: the action sheet with VoiceOver and large text.

### Run filtered to one project · 18 December 2026

- **Count the project's own line.** With Run filtered to one project, each row's ring, the headline and the To buy/Covered split count that project's line only: its to-buy less purchases queued on this iPhone, applied the way the server will (in line order, within each purchase's lines). Before, a covered line still showed the part's total across projects, which Borrow made obvious.
- **Purchases follow the filter.** Recording a purchase from a project's view limits it to that project's line, so the server doesn't fill another project first. The all-projects view is unchanged.

### Build tab · 22 December 2026

For printed parts and assembly steps, reviewed Apple’s [Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars) and [Segmented controls](https://developer.apple.com/design/human-interface-guidelines/segmented-controls).

- **One tab, two segments.** Build sits between Projects and Agent. The tab bar stays at five items, with no overflow. Print and Assemble are closely related views of the same plan, so they share a segmented control instead of taking two tabs.
- **Pick a project in the toolbar.** Each build belongs to one project, and a repository's variants such as a mini and a trailer are separate projects. When more than one project has a plan, a menu in the toolbar switches between them.
- **Plates, not parts, are the unit of printing.** Each plate shows its material, nozzle, the settings to keep in monospaced text, and the agent's notes. Start, Mark printed and Stop write the same order, receipt and cancellation a bought part gets, so printing counts as incoming stock. A swipe records one printed copy when a plate fails partway.
- **Trial plates come first.** A fit test is ticked once it's been checked, and never adds to the counts of production parts.
- **Printed parts are made, not bought.** They're left out of Run, the project's open count and the Expedition, and shown only under Build.
- **The next step leads Assemble.** Steps are grouped by phase. Each has a tick, and says which of its parts aren't in hand yet. A step's page keeps a note, such as what was changed.
- **Apply all.** In Agent, an agent's current proposals for a project can be applied together after one confirmation. Out-of-date proposals stay for review.

Still to check on a phone: the segmented control and plate actions with VoiceOver and large text.
Checked on 23 December 2026 in the iPhone 17 simulator on iOS 27.0: `testBuildPrintAndAssemble` passes and both pages look right. Still to look at: Apply all.

### 3D model · 23 December 2026

For the model viewer, reviewed Apple’s [Gestures](https://developer.apple.com/design/human-interface-guidelines/gestures), [Motion](https://developer.apple.com/design/human-interface-guidelines/motion), [Segmented controls](https://developer.apple.com/design/human-interface-guidelines/segmented-controls) and [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility).

- **A third page in Build.** Model joins Print and Assemble, since all three show the same plan. It fills the page instead of sitting in a list, so a drag always turns the model and never scrolls.
- **Three ways to look.** Assembled, Exploded and Inside, in a second segmented control within thumb reach. A step opens in the view its plan names.
- **Familiar gestures, never the only way.** One finger turns, two fingers move, a pinch zooms, a tap picks a part. Each has another route: the Parts list finds a part by name, Reset puts the camera back, and turning, tilting and zooming are VoiceOver actions.
- **Translucent means not printed yet.** The page says so in words, with the count. Copies fill in as they’re printed. Bought parts are always solid, because only printing is tracked piece by piece here.
- **Pointing out doesn’t take over.** The parts in question turn the action color and the rest fades. A tap never moves the camera. Choosing from the list, a step or a plate does, because the part may be out of view.
- **Follow the assembly without leaving the model.** Show in 3D on a step opens a card with the step, its detail, previous and next, and Mark done.
- **Motion is short and optional.** Moves take under half a second, a touch interrupts them, and Reduce Motion turns them off.
- **Offline after the first look.** A model is downloaded once, checked against its SHA-256 and kept, then removed when no project uses it.

Checked in the iPhone 17 simulator on iOS 27.0 in light mode, and on iPhone Duo (iOS 27.1, unfolded) in dark mode: all three views, the parts list, the part and step cards, turning, zooming and Reset. Still to check on a phone: frame rate with the largest model, two-finger gestures, VoiceOver, and the card at the largest text sizes.

### Quantities on iOS 27 · 23 December 2026

iOS 27 puts the cursor before a right-aligned number, so typing 8 over 1 gave 81. Tapping a quantity now selects the whole number and typing replaces it, on every iOS version.

### Installed parts · 25 December 2026

For using up stock, reviewed Apple’s [Action sheets](https://developer.apple.com/design/human-interface-guidelines/action-sheets), [Alerts](https://developer.apple.com/design/human-interface-guidelines/alerts) and [Steppers](https://developer.apple.com/design/human-interface-guidelines/steppers).

- **Mark them where the work is.** A build step and a project’s menu offer Mark Parts Installed for what is reserved there. A part’s Stock page does it per project, and is where pieces are put back.
- **One sheet, a number per part.** Each part starts at everything reserved, since that is what usually went in. A part that another open step also uses starts at none, because the plan doesn’t say how many each step takes. Quantities are typed, not stepped, since a bag of screws would take too many taps.
- **It can be undone, so it isn’t an alert.** The sheet’s Confirm is the only confirmation. Ticking a step never uses up stock by itself.
- **Installed isn’t missing.** Installed parts still count as covered, printed and in hand, and leave only On Hand. They are never offered to another project.
- **Deleting says what comes back.** The alert says parts not marked as installed go back to stock, because deleting a finished build would otherwise fill the shelf with parts that aren’t there.
- **Works offline.** The server takes at most what is there, so a queued change can’t fail. A server that doesn’t know the command isn’t offered it.

Still to check on a phone: the sheet with the largest text sizes, and VoiceOver on its quantity fields.

### Computers · 25 December 2026

For connecting a computer, reviewed Apple’s [Toggles](https://developer.apple.com/design/human-interface-guidelines/toggles) and [Action sheets](https://developer.apple.com/design/human-interface-guidelines/action-sheets).

- **One thing to connect.** Settings has one Computers page instead of Workstations. It also lists CLI and agent access, which only the CLI could show or revoke before.
- **One code, one command.** Connect a Computer shows the code and the whole command to copy, with `--server` for a self-hosted server. The recovery key stays on the phone’s side.
- **The sheet finishes the job.** It says when the computer has connected, and offers Messages right there.
- **Messages are a switch, off at first.** They can start work on the computer, so turning them on is always the engineer’s own act. Turning them off asks first only when project threads would be disconnected.
- **Say what is left to do.** With Messages on and no relay running, the page names the command to run.

Still to check on a phone: VoiceOver reading the code, and copying the command to a real computer.

### Messages in the Agent tab · 25 December 2026

The owner found that Agent asked for a new computer when one was already connected, with the switch it needed hidden in Settings. Apple’s [Settings](https://developer.apple.com/design/human-interface-guidelines/settings) guidance puts options that affect one task within that task.

- **The switch is where messages are.** Agent lists every connected computer with its Messages switch. The Computers page keeps the same switch beside Disconnect.
- **Connecting is second.** Connect a Computer sits below the list and always opens the dialog with a fresh code, for a different computer. The full-page prompt appears only once the server has said there is no computer, never because the phone is offline.
- **No dead end after the switch.** With Messages on and no project thread yet, the tab shows the commands to run on the computer.
- **Up to date on return.** Coming back to the app or the tab reads the list again, since a computer is usually connected while the phone is in the other hand.

### iPhone sizes, split views and printed parts · 25 December 2026

**Design for iPhone 17, iPhone 17 Pro Max and iPhone 17e first.** The owner decided this. iPhone Duo is additional support, and iPad sizes have their own card. Reviewed Apple’s [Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo), [Split views](https://developer.apple.com/design/human-interface-guidelines/split-views), [Layout](https://developer.apple.com/design/human-interface-guidelines/layout) and [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility).

- **Split only where there is width.** Apple advises a split view in a regular environment and not in a compact one. Projects and Settings split by size class, never by device. A compact iPhone keeps one list and the same pushes as before.
- **The open project stays highlighted** beside its contents. With nothing chosen, the first project is open. Settings stays one page, with Computers beside it.
- **Section headers and footers use the secondary text color.** In a screenshot, the system’s gray came to about 3.7:1 for footers on our background. Apple’s minimum for text up to 17 points is 4.5:1.
- **Buttons in rows take taps 44 points high.** They only took them on the text itself, about 20 points. When titles don’t fit side by side they stack.
- **Red text and counts have their own colors.** The system’s red and its gray for values were too faint on our cards.
- **Sheets open full height at accessibility text sizes,** so the line that says what saving does isn’t behind the button.
- **The main screens are looked at on every size.** The UI tests walk them in light, dark and large text, take screenshots and list what Apple’s accessibility audit finds. The list is for a person to read: it also flags text that is only passing behind the tab bar.

Not seen yet: the unfolded inner display of iPhone Duo. The simulator starts folded, and its command line can’t open it. The two columns were checked on iPhone 17 Pro Max in landscape.

**A printed part is work as soon as it is on the BOM.**

- Projects counts parts to buy and parts not printed yet separately. A part on the printer isn’t printed. Run says “Nothing left to buy” instead of “Everything is covered”, and says how many pieces aren’t printed yet, counted like the project’s Print page.
- Build lists every printed part, with or without a plan. What the plates don’t cover goes under Not on a Plate Yet, with the plate’s own buttons. The quantity stays on the BOM line, so there is no second number to disagree with it.
- A part without a nozzle or settings says so. A guessed setting would look official.

### Build inside projects, Inventory, tags and prices · 25 December 2026

Asked for by the owner. Reviewed Apple’s [Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars), [Segmented controls](https://developer.apple.com/design/human-interface-guidelines/segmented-controls), [Search fields](https://developer.apple.com/design/human-interface-guidelines/search-fields), [Searching](https://developer.apple.com/design/human-interface-guidelines/searching) and [Entering data](https://developer.apple.com/design/human-interface-guidelines/entering-data).

- **Tabs are independent sections.** Printing and assembly always belong to one project, so they are pages of that project: Parts, Print, Assemble, Model. A project with nothing to print or assemble shows only its parts. Each project remembers its page.
- **Projects shows the printing at a glance,** since the tab that did is gone: “3 of 8 printed” on the project’s row.
- **Inventory takes the free tab.** It lists every part in the workspace, printed ones too, with what each project has and needs, and what nobody has reserved. It replaces On Hand, which left out parts with none in stock. Changed on 27 December 2026: see “Inventory lists what is there”.
- **The broad view first.** Inventory opens on All, with Free and On Order beside it. Category, printed parts and tags narrow it further, from a menu or as search tokens. Apple suggests offering tokens as suggestions, because people don’t know which exist. Active filters are listed above the parts, with Clear.
- **Tags are free text.** Agents add them without asking, but can’t remove one the engineer set (owner’s decision, 17 December 2026).
- **An estimate and a payment are two different numbers.** A part has an estimate per piece, with who checked it and when. A purchase has an optional amount paid. A project’s cost uses payments where there are any and estimates for the rest, and says how many parts have neither. A total that hid the gaps would look exact.
- **Never add two currencies.** Each has its own total. An exchange rate would be one more number that goes stale.
- **A price never holds up a purchase.** The field is optional, last, and can be filled in later from the part’s stock.
- **Prices can be switched off** in Settings. Then no amount shows anywhere and the app doesn’t ask what a part cost. The setting is this iPhone’s own; saved prices stay.

To check on a phone: the four pages at large text, tokens with the keyboard open, the decimal keyboard with a Turkish region, and VoiceOver on the filter summary.

### Replacing the recovery key · 25 December 2026

Reviewed Apple’s [Managing accounts](https://developer.apple.com/design/human-interface-guidelines/managing-accounts), [Sheets](https://developer.apple.com/design/human-interface-guidelines/sheets) and [Action sheets](https://developer.apple.com/design/human-interface-guidelines/action-sheets).

- **Say what it does before asking for anything.** The first step lists what stops working and what stays, then asks for the current key.
- **Nothing changes until the new key is entered back.** “I saved it” is easy to tap without saving. Reading the key back proves it.
- **Back only where it is safe.** From the last step, Back shows the new key again. From the new key there is only Cancel, since starting over would make the saved copy worthless.
- **Cancel asks once a new key exists,** and says which key works. Swiping the sheet away is off from then on.
- **Never guess which key works.** When the answer is lost and the app can’t find out, it says to keep both.
- **The last step is a short to-do list:** delete the old copies, sign in on other phones, connect the named computers.
- **The signed-out message covers a replaced key.** Another phone can’t know why its session ended, so it names both cases and says that unsynced changes are still there.

To check on a phone: filling both keys from a password manager, reading a saved QR from Photos, and VoiceOver through the four steps.

### Storage · 26 December 2026

Reviewed Apple’s [Menus](https://developer.apple.com/design/human-interface-guidelines/menus), [Pull-down buttons](https://developer.apple.com/design/human-interface-guidelines/pull-down-buttons), [Action sheets](https://developer.apple.com/design/human-interface-guidelines/action-sheets) and [Settings](https://developer.apple.com/design/human-interface-guidelines/settings), from their published summaries.

- **One page for both places.** Settings → Storage shows what 3D models take on the server and on this iPhone, and each model says where it is: server, iPhone, or only one of them.
- **Models download by themselves** after a sync (owner’s decision), so they open in a shop without signal. Low Data Mode holds that back until a model is opened.
- **The server never drops the last copy by itself.** It makes room only from models an iPhone has reported saving. The engineer may delete the last copy, and the confirmation says that it is the last.
- **Deleting is two steps.** A menu on each model, then an action sheet that says what remains. The large red buttons clear one place at a time, never both.
- **A deleted model stays deleted on this iPhone** until the engineer opens it. Downloading it again at the next sync would undo what they just did.
- **Each account has its own models on this iPhone.** Saving, cleaning up or “Delete all” in one account leaves another’s alone, because its copy may be the last.

To check on a phone: the menu and both action sheets with VoiceOver, the page at large text, and a download over mobile data.

### Liquid Glass chrome, progressive disclosure and field momentum · 27 December 2026

Reviewed Apple's current [Materials / Liquid Glass](https://developer.apple.com/design/human-interface-guidelines/materials), [Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars), [Toolbars](https://developer.apple.com/design/human-interface-guidelines/toolbars), [Lists and tables](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables), [Disclosure controls](https://developer.apple.com/design/human-interface-guidelines/disclosure-controls), [Menus](https://developer.apple.com/design/human-interface-guidelines/menus), [Sheets](https://developer.apple.com/design/human-interface-guidelines/sheets), [Search fields](https://developer.apple.com/design/human-interface-guidelines/search-fields), [Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback), [Motion](https://developer.apple.com/design/human-interface-guidelines/motion), [Playing haptics](https://developer.apple.com/design/human-interface-guidelines/playing-haptics), [SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols), and [Writing](https://developer.apple.com/design/human-interface-guidelines/writing).

- **Two-layer Liquid Glass hierarchy.** Keep the existing Porcelain/Ink/Cobalt/Periwinkle/Emerald/Amber palette on the content layer; let the functional chrome layer use native iOS 26/27 Liquid Glass without opaque custom bars fighting it. On iOS 26+, `TabView` uses `.tabBarMinimizeBehavior(.onScrollDown)`, except with VoiceOver or Switch Control on, bottom action bars use transparent `.safeAreaBar(edge: .bottom)` (with `safeAreaInset` fallback on iOS 18–25) instead of opaque slabs, partial sheets keep native glass backgrounds, `ModelViewer` overlay controls use `GlassEffectContainer` + `.glassEffect(.regular.interactive(), ...)`, and `UndoBar` floats cleanly as a glass pill with a live countdown ring.
- **Cut verbosity and empty placeholder tax.** Remove the permanent Run instructional sentence in favor of a one-time dismissible tip. Hide `CostRow` on `ProjectDetail` while 0 parts are priced (still reachable from the toolbar menu). Make `Estimate` and `Tags` single tappable rows on `PartDetail` instead of stacking separate action rows beneath them, while keeping `Show at counter` and `Record purchase` within one-handed thumb reach in `.safeAreaBar(edge: .bottom)` without an opaque slab. Consolidate `SettingsView` with inline status values (connected count, phone storage) while keeping safety explanations for Messages and replacing the recovery key intact.
- **Progressive disclosure over dense walls.** Keep `Covered` on Run expanded by default (so newly bought rows and undo remain immediately visible) with a collapsible section header to fold it away on long runs. Replace stacked `SyncLine` text on Run with a compact tappable status pill (quiet when current and freshly synced; tapping opens a popover with exact timestamp and Sync Now). In `PrintQueue`, surface material/nozzle/time/grams as compact metadata chips and tuck verbose slicer settings and notes inside a collapsible `DisclosureGroup`. In `StockView`, lead with a compact stat strip (`On hand`, `Free`, `Reserved`) and move secondary/destructive lot actions (`Edit paid`, `Reverse`) into a trailing menu while keeping primary actions inline. In `InventoryView`, keep rows scannable (code, name, prominent stock badge, single compact metadata line) while preserving the complete VoiceOver summary.
- **Tactile progression and one-handed ergonomics.** Add spring press scale to primary/secondary buttons, a completion pop and `.symbolEffect(.bounce)` on `QuantityRing` when a row reaches zero, animated progress capsules on Run and Projects, a Next-Stop Handoff banner when a stop's items are covered, a context menu (`Got all`, `Got 1`, `Copy part number`, `Show at counter`) on Run rows, quick search on Run, 1-tap copy on `PartDetail`, and a celebratory completion state on `WelcomeView`'s `TryCard`. Gate all non-essential motion on `accessibilityReduceMotion`.

Still to check on iPhone 17, 17 Pro Max, and 17e (light, dark, and Accessibility Large Text on iOS 27): Liquid Glass legibility over dense lists and 3D models, scroll-edge behavior under `.safeAreaBar`, VoiceOver order on collapsible headers and inline tappable rows, and Reduce Motion / Increase Contrast behavior.

### Inventory lists what is there · 27 December 2026

Asked for by the owner. Reviewed Apple’s [Searching](https://developer.apple.com/design/human-interface-guidelines/searching), [Toggles](https://developer.apple.com/design/human-interface-guidelines/toggles) and [Menus](https://developer.apple.com/design/human-interface-guidelines/menus).

- **Inventory opens on On Hand.** It lists parts that exist, whether free or assigned to a project. Rows that only said “None on hand” repeated what Run and Projects already say. A purchase counts at once, before it syncs.
- **Missing parts are a choice, off at first.** “Include parts not on hand” is a checked item in the filter menu. While it is on, the first segment reads All, so the current scope is always named.
- **On Order is unchanged.** It still lists a part nobody has yet, once it is ordered or printing.
- **An empty result explains itself.** When the only matches are parts nobody has, the page says so and offers to include them, instead of “No results”.

Still to check on a phone: the filter menu, both empty states, and large text.

### Field purchase and agent review · 27 December 2026

Reviewed Apple’s [Entering data](https://developer.apple.com/design/human-interface-guidelines/entering-data), [Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback), [Undo and redo](https://developer.apple.com/design/human-interface-guidelines/undo-and-redo), [Searching](https://developer.apple.com/design/human-interface-guidelines/searching), [Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons), [Typography](https://developer.apple.com/design/human-interface-guidelines/typography), [Motion](https://developer.apple.com/design/human-interface-guidelines/motion) and [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility).

- Keep a filtered project visible through detail, counter and purchase. Offer only quantities that can be recorded, using offline balances. Keep the immediate Undo action available at each purchase origin and show its remaining window. Surface stop failures where the action happens.
- Teach the ring before the first row. Show sync interruptions alongside pending counts. Tailor empty actions to the active scope and distinguish searches. Allow first-project creation and adding a part from an empty filtered Run using the same sheets as Projects, so shoppers can fill the gap without losing their filter. Keep the entire counter code readable, adapt controls to large text, announce disclosure state and respect reduced motion.
- Show photo preparation and draft length before sending. Allow cancellation without attaching a late result.
- Validate on iPhone with two projects sharing a part, a four-digit order, offline replay, a refused edit, camera and slow Photos downloads, VoiceOver, maximum text, Increase Contrast, Reduce Transparency and Reduce Motion. Check counter readability in daylight and bottom bars with the keyboard.

### Field review follow-up · 27 December 2026

Rechecked Apple’s [Entering data](https://developer.apple.com/design/human-interface-guidelines/entering-data), [Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback), [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) and [Typography](https://developer.apple.com/design/human-interface-guidelines/typography). Count the entire outgoing message against the relay limit, including the attached part’s context. Show the available space for the draft and preserve the draft when the limit changes. Keep recovery validation feedback visible above the keyboard with the action it affects. Verify long part specs, combined Unicode characters, removing a topic, an incorrect key with the keyboard open, VoiceOver and accessibility text sizes on iPhone.

### Empty Run and purchase feedback · 27 December 2026

Reviewed Apple’s [Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback), [Undo and redo](https://developer.apple.com/design/human-interface-guidelines/undo-and-redo), [Buttons](https://developer.apple.com/design/human-interface-guidelines/buttons) and [Layout](https://developer.apple.com/design/human-interface-guidelines/layout). Keep status available above an empty list, including filtered results and pending changes. Size empty-state buttons to their labels and allow wrapping. Place Undo above the stationary part and stop actions so it cannot replace a button under a thumb. Keep portrait as the primary tour with a short rotation check. Validate Undo and action frames before and after a receipt, empty filters with sync paused, long labels and returning from landscape.

### iPhone 17 screenshot review · 27 December 2026

Codemagic 6b3112252ec2fb6a1d45f3cd, Xcode and iOS 27.3. Reviewed Apple’s [Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars), [Color](https://developer.apple.com/design/human-interface-guidelines/color), [Text fields](https://developer.apple.com/design/human-interface-guidelines/text-fields) and [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility).

- The tab bar hides on scroll. This is the owner’s decision, to leave more room for the list, so don’t change it without asking. The hidden destinations are absent from the accessibility hierarchy, so the bar stays while VoiceOver or Switch Control is on. On a phone, turn VoiceOver on with a list already scrolled and check that all five tabs come back and can be reached.
- Preserve the action color on focused parts and the translucent context around them. The wheel selection, rotation and touch captures lost all color even though the step view showed blue wheels. The follow-up run still lost color with separate mesh children. Restore direct material updates and compare images before and after returning from part detail.
- Let the recovery sheet finish presenting before entering a key and dismiss before capturing Run. Keep controls tappable across their full visible shape. Recheck the keyboard, all three appearance tours, one-handed tab switching, drawing after orbiting the model, and performance on large assemblies on a phone.
- In the priced purchase capture the keyboard and Save bar clip the bottom of the price row. Use the smaller shared row gap for priced purchases and check that the currency control clears Save while the keyboard is up. Recheck the simulator’s invalid-frame warning when switching currencies.
