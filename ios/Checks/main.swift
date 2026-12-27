import Foundation

let project = LedgerCommand(type: .project, name: "Lab, \"A\"")
let part = NewPart(name: "Clamp", code: "=42", spec: "two\nlines", category: "mechanical", material: "Steel")
let add = LedgerCommand(type: .addLine, projectID: project.id, part: part, quantity: "3", reference: "CAD")
let edit = LedgerCommand(type: .editLine, lineID: add.id, baseRevision: 1, quantity: "6", reference: "CAD2")
var local = OfflineState(workspace: Workspace(projects: []))
local.edits = [project, add, edit].map { QueuedEdit(command: $0, label: "Test", earlierPurchases: []) }
let saved = try JSONEncoder().encode(local)
var restored = try JSONDecoder().decode(OfflineState.self, from: saved)
let item = restored.projected.parts[0]
precondition(item.outstanding == 6 && item.requirements[0].revision == 2)
let export = Project(name: project.name!, parts: [PartStatus(part: item, queued: [])]).csv
precondition(export.contains("\"Lab, \"\"A\"\"\""))
precondition(export.contains("\"'=42\"") && export.contains("\"two\nlines\""))
precondition(export.contains("\"6\",\"each\",\"CAD2\",\"2\""))
restored.edits?[2].rejected = true
precondition(restored.projected.parts[0].required == 3)
let old = try JSONDecoder().decode(OfflineState.self, from: Data(#"{"workspace":{"parts":[]},"pending":[]}"#.utf8))
precondition(old.unsent == 0)
let shared = Part(id: "bearing", name: "Bearing", code: "608", spec: "",
    requirements: [.init(project: "A", quantity: 2, toBuy: 0), .init(project: "B", quantity: 2, toBuy: 2)],
    purchased: 2)
let status = PartStatus(part: shared, queued: [])
precondition(Project(name: "A", parts: [status]).open == 0)
precondition(Project(name: "B", parts: [status]).open == 1)

func lot(_ received: String) -> Lot { Lot(id: UUID(), quantity: 1, free: 1, received: received, review: false) }
precondition(lot("2026-12-14T17:57:08.123456+00:00").receivedAt != nil)
precondition(lot("2026-12-14T17:57:08+00:00").receivedAt == Date(timeIntervalSince1970: 1_797_271_028))

// A refused purchase steps aside for later purchases and edits, and is never dropped.
var queue = OfflineState()
queue.pending = [Purchase(partID: "gone", quantity: 1), Purchase(partID: "bearing", quantity: 2)]
queue.edits = [QueuedEdit(command: project, label: "Test", earlierPurchases: [queue.pending[0].id])]
precondition(queue.nextPurchase(held: nil)?.partID == "gone" && queue.nextEdit == nil)
precondition(queue.nextPurchase(held: queue.pending[0].id) == nil)
// Nothing to send while the purchase can be undone, and something the moment it can't.
precondition(!queue.hasWork(held: queue.pending[0].id) && queue.hasWork(held: nil))
queue.pending[0].rejected = true
precondition(queue.nextPurchase(held: nil)?.partID == "bearing" && queue.nextEdit != nil)
precondition(queue.refused.count == 1 && queue.unsent == 3)
queue.edits?[0].rejected = true
precondition(queue.nextPurchase(held: nil) == nil)
// Rename, delete and proposals show up before the server confirms them.
let kept = ProjectInfo(id: UUID(), name: "Kept"), doomed = ProjectInfo(id: UUID(), name: "Doomed")
let shaft = Part(id: "shaft", name: "Shaft", code: "S8", spec: "",
    requirements: [.init(project: "Kept", quantity: 1, projectID: kept.id), .init(project: "Doomed", quantity: 2, projectID: doomed.id)],
    purchased: 0)
func proposal(_ project: ProjectInfo) -> Proposal {
    Proposal(id: UUID(), projectID: project.id, project: project.name, author: "codex", reference: nil, quantity: 2,
             current: 1, code: "S8", name: "Shaft", action: "change", replaces: nil, stale: false)
}
var changes = OfflineState(workspace: Workspace(parts: [shaft], projects: [kept, doomed],
                                                proposals: [proposal(kept), proposal(doomed), proposal(kept)]))
changes.edits = [
    LedgerCommand(type: .renameProject, name: "Renamed", projectID: kept.id),
    LedgerCommand(type: .deleteProject, projectID: doomed.id),
    LedgerCommand(type: .approve, proposalID: changes.workspace.proposals![2].id),
].map { QueuedEdit(command: $0, label: "Test", earlierPurchases: []) }
let changed = changes.projected
precondition(changed.projects?.map(\.name) == ["Renamed"])
precondition(changed.parts[0].requirements.map(\.project) == ["Renamed"])
precondition(changed.proposals?.count == 1 && changed.proposals?[0].project == "Renamed")
precondition(Project(name: "Renamed", parts: [], projectID: kept.id).id == kept.id.uuidString)
precondition(Project(name: "Local", parts: []).id == "Local")

// The transcript: delivery apart from progress, requests and their outcome, and what waits on the iPhone.
let host = Workstation(id: UUID(), name: "iMac", online: false, seen: nil,
    bindings: [ThreadBinding(id: UUID(), projectID: kept.id, project: "Kept", agent: "codex", label: "Thread")])
let asked = UUID(), approval = UUID(), first = UUID(), second = UUID()
let feed = try JSONDecoder().decode(RelayFeed.self, from: Data("""
{"cursor": 9, "events": [
 {"seq": 1, "projectID": "\(kept.id)", "bindingID": "\(host.bindings[0].id)", "messageID": "\(first)", "kind": "message", "body": {"text": "Hi", "attempt": 1, "photo": true}, "at": "2026-12-16T09:00:00+00:00"},
 {"seq": 2, "projectID": "\(kept.id)", "bindingID": "\(host.bindings[0].id)", "messageID": "\(first)", "kind": "status", "body": {"state": "running", "attempt": 1}, "at": "2026-12-16T09:00:01+00:00"},
 {"seq": 3, "projectID": "\(kept.id)", "bindingID": "\(host.bindings[0].id)", "messageID": "\(first)", "kind": "activity", "body": {"item": "fileChange", "status": "started"}, "at": "2026-12-16T09:00:02+00:00"},
 {"seq": 4, "projectID": "\(kept.id)", "bindingID": "\(host.bindings[0].id)", "messageID": "\(first)", "kind": "activity", "body": {"item": "fileChange", "status": "completed", "files": 3}, "at": "2026-12-16T09:00:03+00:00"},
 {"seq": 5, "projectID": "\(kept.id)", "bindingID": "\(host.bindings[0].id)", "messageID": "\(first)", "kind": "request", "body": {"requestID": "\(asked)", "type": "question", "expires": "2026-12-16T09:10:00.123456+00:00", "questions": [{"id": "q", "header": "", "question": "Which?", "options": [{"label": "A", "description": ""}], "other": false}]}, "at": "2026-12-16T09:00:04+00:00"},
 {"seq": 6, "projectID": "\(kept.id)", "bindingID": "\(host.bindings[0].id)", "messageID": "\(first)", "kind": "request", "body": {"requestID": "\(approval)", "type": "fileChange", "expires": "2026-12-16T09:10:00+00:00", "files": ["a.py", "b.py"]}, "at": "2026-12-16T09:00:05+00:00"},
 {"seq": 7, "projectID": "\(kept.id)", "bindingID": "\(host.bindings[0].id)", "messageID": "\(first)", "kind": "resolution", "body": {"requestID": "\(approval)", "state": "answered", "decision": "accept"}, "at": "2026-12-16T09:00:06+00:00"},
 {"seq": 8, "projectID": "\(kept.id)", "bindingID": "\(host.bindings[0].id)", "messageID": "\(first)", "kind": "agent", "body": {"text": "Done"}, "at": "2026-12-16T09:00:07+00:00"},
 {"seq": 9, "projectID": "\(kept.id)", "bindingID": "\(host.bindings[0].id)", "messageID": "\(second)", "kind": "message", "body": {"text": "Next", "attempt": 1}, "at": "2026-12-16T09:00:08+00:00"}
]}
""".utf8))
var cache = RelayCache(hosts: [host])
cache.append(feed)
cache.append(feed)
precondition(cache.events.count == 9 && cache.cursor == 9)
cache.photos[first] = "first.jpg"
cache.outbox = [QueuedMessage(projectID: kept.id, bindingID: host.bindings[0].id, text: "Later"),
                QueuedMessage(projectID: kept.id, bindingID: UUID(), text: "Old thread", refused: "binding_changed"),
                QueuedMessage(projectID: doomed.id, bindingID: nil, text: "Elsewhere")]
let talk = Conversation.build(cache, project: kept.id, online: true)
precondition(talk.map(\.text) == ["Hi", "Next", "Later", "Old thread"])
let everyone = Conversation.all(cache, online: true)
precondition(everyone[kept.id] == talk && everyone[doomed.id]?.map(\.text) == ["Elsewhere"] && everyone.count == 2)
precondition(talk[0].delivery == .working && talk[0].photo == "first.jpg")
// The workstation is offline, so a queued message waits for it even though the iPhone is online.
precondition(talk[1].delivery == .waitingForWorkstation && talk[1].photo == nil)
precondition(talk[2].delivery == .onPhone && talk[3].delivery == .needsReview && talk[3].reason == "binding_changed")
precondition(talk[0].replies.count == 4)
guard case .activity(_, let item, let state, let files) = talk[0].replies[0],
      item == "fileChange", state == "completed", files == 3,
      case .request(let question) = talk[0].replies[1], case .request(let allowed) = talk[0].replies[2],
      case .agent(_, "Done") = talk[0].replies[3] else { preconditionFailure("unexpected replies") }
precondition(!question.isApproval && question.questions[0].options[0].label == "A" && question.state == .open)
precondition(question.expires != nil && question.current(at: question.expires!) == .expired)
precondition(question.current(at: question.expires!.addingTimeInterval(-1)) == .open)
precondition(allowed.isApproval && allowed.files == ["a.py", "b.py"] && allowed.state == .answered && allowed.decision == "accept")
precondition(Delivery(server: "queued", online: true) == .delivered && Delivery(server: "uncertain", online: true).cancellable)
precondition(Delivery(server: "completed", online: true).finished && !Delivery(server: "running", online: true).cancellable)
let reloaded = try JSONDecoder().decode(OfflineState.self, from: JSONEncoder().encode(OfflineState(relay: cache)))
precondition(reloaded.relay == cache && reloaded.unsent == 3)
let about = Part(id: "b", name: "Bearing", code: "608", spec: "8 mm", requirements: [], purchased: 0)
precondition(Conversation.text("Fit?", about: about, in: "Kept") == "About 608 (Bearing, 8 mm) in Kept:\nFit?")
precondition(Conversation.text("Fit?", about: nil, in: "Kept") == "Fit?")

extension Part {
    static let samplesForChecks = [
        Part(id: "gear", name: "Gear", code: "G1", spec: "", requirements: [.init(project: "A", quantity: 2, toBuy: 2)], purchased: 0),
        Part(id: "nut", name: "Nut", code: "N1", spec: "", requirements: [.init(project: "A", quantity: 1, toBuy: 0)], purchased: 1),
        Part(id: "washer", name: "Washer", code: "W1", spec: "", requirements: [.init(project: "A", quantity: 3, toBuy: 3)], purchased: 0),
    ]
}

// Expedition: shops, the run, and where each part is bought.
let shopA = Shop(id: UUID(), name: "Karaköy", address: "Kemankeş Cd. 12", latitude: 41.0236, longitude: 28.9772, note: "")
let shopB = Shop(id: UUID(), name: "Perpa", address: "", latitude: nil, longitude: nil, note: "")
var trip = OfflineState(workspace: Workspace(parts: Part.samplesForChecks, projects: [], shops: [], stops: []))
trip.edits = [
    LedgerCommand(type: .saveShop, name: shopB.name, shopID: shopB.id, address: "", note: ""),
    LedgerCommand(type: .saveShop, name: shopA.name, shopID: shopA.id, address: shopA.address, latitude: shopA.latitude,
                  longitude: shopA.longitude, note: ""),
    LedgerCommand(type: .planRun, stops: [RunStop(shopID: shopA.id, partIDs: ["gear"]), RunStop(shopID: shopB.id, partIDs: ["nut"])]),
].map { QueuedEdit(command: $0, label: "Test", earlierPurchases: []) }
var planned = trip.projected
precondition(planned.shops?.map(\.name) == ["Karaköy", "Perpa"])
let statuses = planned.parts.map { PartStatus(part: $0, queued: []) }
var route = Itinerary(shops: planned.shops!, stops: planned.stops!, parts: statuses)
precondition(route.legs.map(\.number) == [1, 2] && route.next?.shop.id == shopA.id)
precondition(route.legs[0].toBuy.map(\.id) == ["gear"] && route.legs[1].covered.map(\.id) == ["nut"])
precondition(route.unassigned.map(\.id) == ["washer"] && route.stop(of: "nut")?.shop.id == shopB.id)
let moved = Itinerary.moving(planned.stops!, from: [1], to: 0)
precondition(moved.map(\.shopID) == [shopB.id, shopA.id])
precondition(Itinerary.moving(planned.stops!, from: [0], to: 2).map(\.shopID) == [shopB.id, shopA.id])
let reassigned = Itinerary.assigning(["nut", "washer"], to: shopA.id, in: planned.stops!)
precondition(reassigned[0].partIDs == ["nut", "washer"] && reassigned[1].partIDs.isEmpty)
var visited = planned.stops!
visited[0].visited = true
route = Itinerary(shops: planned.shops!, stops: visited, parts: statuses)
precondition(route.next?.shop.id == shopB.id)
trip.edits?.append(QueuedEdit(command: LedgerCommand(type: .deleteShop, shopID: shopA.id), label: "Test", earlierPurchases: []))
planned = trip.projected
precondition(planned.shops?.map(\.id) == [shopB.id] && planned.stops?.map(\.shopID) == [shopB.id])
precondition(shopA.googleMapsURL.absoluteString == "https://www.google.com/maps/dir/?api=1&destination=41.0236%2C28.9772")
precondition(shopB.googleMapsURL.absoluteString == "https://www.google.com/maps/dir/?api=1&destination=Perpa")
let spaced = Shop(id: UUID(), name: "A & B", address: "Cd. 5, İstanbul", latitude: nil, longitude: nil, note: "")
precondition(URLComponents(url: spaced.appleMapsURL, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "A & B, Cd. 5, İstanbul")
precondition(!spaced.googleMapsURL.absoluteString.contains(" ") && spaced.googleMapsURL.absoluteString.contains("%26"))
precondition(spaced.googleMapsURL.absoluteString.hasSuffix("A%20%26%20B%2C%20Cd.%205%2C%20%C4%B0stanbul"))
let stopJSON = try JSONDecoder().decode(RunStop.self, from: Data(#"{"shopID":"\#(shopA.id)"}"#.utf8))
precondition(stopJSON.partIDs.isEmpty && !stopJSON.visited)
let workspaceJSON = try JSONDecoder().decode(Workspace.self, from: Data("""
{"parts": [], "projects": [], "shops": [{"id": "\(shopA.id)", "name": "K", "address": "", "latitude": null, "longitude": null, "note": ""}],
 "stops": [{"shopID": "\(shopA.id)", "partIDs": ["x"], "visited": true}]}
""".utf8))
precondition(workspaceJSON.shops?.first?.hasLocation == false && workspaceJSON.stops?.first?.visited == true)

// The nearby reminder: a located shop, something to buy, and a quiet spell after it fires.
var reminder = NearbyReminder(shopID: shopA.id, reach: .shop)
let noon = Date(timeIntervalSince1970: 1_797_422_400)
precondition(reminder.radius == 150 && NearbyReminder(shopID: shopA.id, reach: .district).radius == 1000)
precondition(reminder.shouldArm(shop: shopA, outstanding: 2, now: noon))
precondition(!reminder.shouldArm(shop: shopB, outstanding: 2, now: noon))
precondition(!reminder.shouldArm(shop: shopA, outstanding: 0, now: noon) && !reminder.shouldArm(shop: nil, outstanding: 2, now: noon))
reminder.firedAt = noon
precondition(!reminder.shouldArm(shop: shopA, outstanding: 2, now: noon.addingTimeInterval(5 * 3600)))
precondition(reminder.shouldArm(shop: shopA, outstanding: 2, now: noon.addingTimeInterval(6 * 3600)))
let reminderRoute = Itinerary(shops: [shopA, shopB], stops: [RunStop(shopID: shopA.id, partIDs: ["nut"])], parts: statuses)
precondition(reminderRoute.outstanding(at: shopA.id, parts: statuses) == 0)
precondition(reminderRoute.outstanding(at: shopB.id, parts: statuses) == 2)
let savedReminder = try JSONDecoder().decode(OfflineState.self, from: JSONEncoder().encode(OfflineState(reminder: reminder)))
precondition(savedReminder.reminder == reminder && savedReminder.unsent == 0)

// Use stock: oldest unreviewed lot first, lines in list order, never past what is short.
let oldLot = Lot(id: UUID(), quantity: 2, free: 2, received: "2026-12-01T09:00:00+00:00", review: false)
let newLot = Lot(id: UUID(), quantity: 5, free: 4, received: "2026-12-10T09:00:00.5+00:00", review: false)
let heldLot = Lot(id: UUID(), quantity: 9, free: 9, received: "2026-11-01T09:00:00+00:00", review: true)
var stocked = Part(id: "bearing", name: "Bearing", code: "608", spec: "", requirements: [
    .init(project: "CNC", quantity: 3, lineID: UUID(), toBuy: 3, incoming: 0, reserved: 0, revision: 1),
    .init(project: "Robot", quantity: 6, lineID: UUID(), toBuy: 4, incoming: 2, reserved: 0, revision: 1),
], purchased: 16, lots: [newLot, heldLot, oldLot])
let stockStatus = PartStatus(part: stocked, queued: [])
precondition(stockStatus.freeStock == 6 && stockStatus.usableStock == 6)
precondition(PartStatus(part: stocked, queued: [Purchase(partID: "bearing", quantity: 5)]).usableStock == 2)
var useState = OfflineState(workspace: Workspace(parts: [stocked]))
useState.edits = [QueuedEdit(command: LedgerCommand(type: .useStock, partID: "bearing"), label: "608", earlierPurchases: [])]
let used = useState.projected.parts[0]
precondition(used.requirements.map { $0.toBuy } == [0, 1] && used.requirements.map { $0.reserved } == [3, 3])
precondition(used.lots?.map(\.free) == [0, 9, 0] && used.outstanding == 1)
stocked.useStock()
precondition(stocked == used)
let roundTrip = try JSONDecoder().decode(LedgerCommand.self, from: JSONEncoder().encode(useState.edits![0].command))
precondition(roundTrip.type == .useStock && roundTrip.partID == "bearing")

// Stock first: a new line reserves free stock when asked, and only for itself.
let bench = ProjectInfo(id: UUID(), name: "Bench")
var spareState = OfflineState(workspace: Workspace(parts: [PartStatus(part: stocked, queued: []).part], projects: [bench]))
spareState.workspace.parts[0] = Part(id: "bearing", name: "Bearing", code: "608", spec: "", requirements: [
    .init(project: "CNC", quantity: 3, lineID: UUID(), toBuy: 3, incoming: 0, reserved: 0, revision: 1),
], purchased: 7, lots: [oldLot, newLot])
var addReserved = LedgerCommand(type: .addLine, projectID: bench.id, partID: "bearing", quantity: "5")
addReserved.useStock = true
spareState.edits = [QueuedEdit(command: addReserved, label: "Bench", earlierPurchases: [])]
let benched = spareState.projected.parts[0]
precondition(benched.requirements.map { $0.toBuy } == [3, 0] && benched.requirements.map { $0.reserved } == [0, 5])
precondition(benched.lots?.map(\.free) == [0, 1])
spareState.edits?[0].command.useStock = nil
precondition(spareState.projected.parts[0].requirements.map { $0.toBuy } == [3, 5])
func proposal(_ action: String, _ current: Int, _ quantity: Int, free: Int?) -> Proposal {
    Proposal(id: UUID(), projectID: UUID(), project: "Bench", author: nil, reference: nil, quantity: quantity,
             current: current, code: "608", name: "Bearing", action: action, replaces: nil, stale: false, free: free)
}
precondition(proposal("add", 0, 4, free: 6).fromStock == 4 && proposal("change", 4, 6, free: 6).fromStock == 2)
precondition(proposal("remove", 4, 0, free: 6).fromStock == 0 && proposal("add", 0, 4, free: nil).fromStock == 0)

// Borrow: only in a project's view, only when nothing is free, only from projects holding some.
let cncLine = UUID(), robotLine = UUID(), rigLine = UUID()
var lending = Part(id: "bearing", name: "Bearing", code: "608", spec: "", requirements: [
    .init(project: "CNC", quantity: 1, lineID: cncLine, toBuy: 0, incoming: 0, reserved: 1, revision: 1),
    .init(project: "Rig", quantity: 2, lineID: rigLine, toBuy: 2, incoming: 0, reserved: 0, revision: 1),
    .init(project: "Robot", quantity: 3, lineID: robotLine, toBuy: 0, incoming: 0, reserved: 3, revision: 1),
], purchased: 4, lots: [Lot(id: UUID(), quantity: 4, free: 0, received: "2026-12-01T09:00:00+00:00", review: false)])
let sharedStatus = PartStatus(part: lending, queued: [])
precondition(sharedStatus.stockOffer(project: nil) == nil && sharedStatus.stockOffer(project: "Robot") == nil)
guard case let .borrow(need, target, lenders)? = sharedStatus.stockOffer(project: "Rig") else { preconditionFailure() }
precondition(need == 2 && target == rigLine && lenders.map(\.project) == ["CNC", "Robot"])
var withFree = lending
withFree.lots = [Lot(id: UUID(), quantity: 5, free: 1, received: "2026-12-01T09:00:00+00:00", review: false)]
precondition(PartStatus(part: withFree, queued: []).stockOffer(project: "Rig") == .use(1, lineIDs: [rigLine]))
var borrowState = OfflineState(workspace: Workspace(parts: [lending]))
var borrowCommand = LedgerCommand(type: .borrow, lineID: rigLine, quantity: "5")
borrowCommand.fromLineID = robotLine
borrowState.edits = [QueuedEdit(command: borrowCommand, label: "608", earlierPurchases: [])]
let lent = borrowState.projected.parts[0].requirements
precondition(lent.map { $0.reserved } == [1, 2, 1] && lent.map { $0.toBuy } == [0, 0, 2])
lending.borrow(1, to: rigLine, from: rigLine)
precondition(lending.requirements.map { $0.reserved } == [1, 0, 3])

// Installed: pieces leave the shelf and stay with their line, at most what is there, as the server does it.
var fitted = Part(id: "bearing", name: "Bearing", code: "608", spec: "", requirements: [
    .init(project: "Robot", quantity: 4, lineID: robotLine, toBuy: 1, incoming: 0, reserved: 3, installed: 0, revision: 1),
    .init(project: "Rig", quantity: 2, lineID: rigLine, toBuy: 2, incoming: 0, reserved: 0, installed: 0, revision: 1),
], purchased: 3, installed: 0)
var fitState = OfflineState(workspace: Workspace(parts: [fitted]))
func queue(_ commands: LedgerCommand...) {
    fitState.edits = commands.map { QueuedEdit(command: $0, label: "608", earlierPurchases: []) }
}
queue(LedgerCommand(type: .install, lineID: robotLine, quantity: "2"))
var fit = fitState.projected.parts[0]
precondition(fit.onHand == 1 && fit.installed == 2 && fit.outstanding == 3)
precondition(fit.requirements[0].reserved == 1 && fit.requirements[0].installed == 2 && fit.requirements[0].held == 3)
queue(LedgerCommand(type: .install, lineID: robotLine, quantity: "9"), LedgerCommand(type: .install, lineID: rigLine, quantity: "1"))
fit = fitState.projected.parts[0]
precondition(fit.onHand == 0 && fit.installed == 3 && fit.requirements[1].installed == 0)
queue(LedgerCommand(type: .install, lineID: robotLine, quantity: "3"), LedgerCommand(type: .uninstall, lineID: robotLine, quantity: "9"))
precondition(fitState.projected.parts[0].requirements[0] == fitted.requirements[0] && fitState.projected.parts[0].onHand == 3)
// A smaller line keeps its installed pieces, and they never become something to lend.
queue(LedgerCommand(type: .install, lineID: robotLine, quantity: "2"),
      LedgerCommand(type: .editLine, lineID: robotLine, baseRevision: 1, quantity: "1"))
fit = fitState.projected.parts[0]
precondition(fit.requirements[0].reserved == 0 && fit.requirements[0].installed == 2 && fit.requirements[0].toBuy == 0)
precondition(PartStatus(part: fit, queued: []).stockOffer(project: "Rig") == nil)
// Used up past the need, or in a deleted project, isn't extra stock.
precondition(PartStatus(part: fit, queued: []).extra == 0)
fitted.requirements = []
fitted.installed = 3
precondition(PartStatus(part: fitted, queued: []).extra == 0)
fitted.installed = 1
precondition(PartStatus(part: fitted, queued: []).extra == 2)
let renamedFit = Part.Requirement(project: "A", quantity: 1, reserved: 0, installed: 1).renamed("B")
precondition(renamedFit.installed == 1)
let oldServer = try JSONDecoder().decode(Part.self, from: Data(#"{"id":"b","name":"B","code":"608","spec":"","requirements":[{"project":"Robot","quantity":2,"lineID":"\#(robotLine)","reserved":2}],"purchased":2}"#.utf8))
precondition(oldServer.onHand == 2 && Fitting(oldServer, line: oldServer.requirements[0]) == nil)

// One project's Run view counts its own line, after queued purchases in server line order.
let aLine = UUID(), bLine = UUID()
let split = Part(id: "bolt", name: "Bolt", code: "M5", spec: "", requirements: [
    .init(project: "Alpha", quantity: 4, lineID: aLine, toBuy: 3, incoming: 0, reserved: 1, revision: 1),
    .init(project: "Beta", quantity: 5, lineID: bLine, toBuy: 5, incoming: 0, reserved: 0, revision: 1),
], purchased: 1)
let open = PartStatus(part: split, queued: [Purchase(partID: "bolt", quantity: 4, lineIDs: [aLine, bLine])])
precondition(open.remaining == 4 && open.lineRemaining == [0, 4])
precondition(open.scoped(to: "Alpha").remaining == 0 && open.scoped(to: "Beta").remaining == 4)
precondition(open.scoped(to: "Beta").needed == 5 && abs(open.scoped(to: "Beta").progress - 0.2) < 0.001)
// A purchase limited to Beta's line skips Alpha's.
let betaOnly = PartStatus(part: split, queued: [Purchase(partID: "bolt", quantity: 2, lineIDs: [bLine])])
precondition(betaOnly.scoped(to: "Alpha").remaining == 3 && betaOnly.scoped(to: "Beta").remaining == 3)
precondition(open.scoped(to: "Beta").purchaseLineIDs == [bLine] && open.purchaseLineIDs == [aLine, bLine])
let scopedBeta = betaOnly.scoped(to: "Beta")
precondition(scopedBeta.stillApplies(to: betaOnly))
var changedPart = split
changedPart.requirements[1].lineID = UUID()
precondition(!scopedBeta.stillApplies(to: PartStatus(part: changedPart, queued: [])))
changedPart.requirements.removeLast()
precondition(!scopedBeta.stillApplies(to: PartStatus(part: changedPart, queued: [])))
var legacySplit = split
legacySplit.requirements[1].lineID = nil
let legacyStatus = PartStatus(part: legacySplit, queued: [])
precondition(!legacyStatus.scoped(to: "Beta").stillApplies(to: legacyStatus))
precondition(legacyStatus.stillApplies(to: legacyStatus))

// Project offers and successive offline edits use the same line balances as the ring.
var stockedSplit = split
stockedSplit.lots = [Lot(id: UUID(), quantity: 8, free: 8, received: "2026-12-01T09:00:00+00:00", review: false)]
let waitingBeta = PartStatus(part: stockedSplit, queued: betaOnly.queued)
precondition(waitingBeta.stockOffer(project: "Beta") == .use(3, lineIDs: [bLine]))
precondition(open.stockOffer(project: "Alpha") == nil)
guard case .borrow(3, bLine, _)? = betaOnly.stockOffer(project: "Beta") else { preconditionFailure() }
let useBeta = LedgerCommand(type: .useStock, partID: split.id)
var betaEdit = QueuedEdit(command: useBeta, label: split.code, earlierPurchases: betaOnly.queued.map(\.id))
betaEdit.command.lineIDs = [bLine]
let afterUse = OfflineState(workspace: Workspace(parts: [stockedSplit]), pending: betaOnly.queued, edits: [betaEdit])
let allocated = PartStatus(part: afterUse.projected.parts[0], queued: afterUse.pending)
precondition(allocated.freeStock == 5 && allocated.lineRemaining == [3, 0])
precondition(allocated.stockOffer(project: "Beta") == nil)
var largeOrder = split
largeOrder.requirements[1].quantity = 1000
largeOrder.requirements[1].toBuy = 1000
precondition(!PartStatus(part: largeOrder, queued: [], project: "Beta").canRecordAll)
let onePiece = Purchase(partID: split.id, quantity: 1, lineIDs: [bLine])
precondition(PartStatus(part: largeOrder, queued: [onePiece], project: "Beta").canRecordAll)

// Slow photo selections must neither send text alone nor overwrite a replacement.
var loadingPhoto = AttachmentLoad()
let firstPhoto = loadingPhoto.begin()
precondition(!AgentDraft("Which one?").canSend(loading: loadingPhoto.current != nil))
let replacementPhoto = loadingPhoto.begin()
precondition(!loadingPhoto.finish(firstPhoto) && loadingPhoto.current == replacementPhoto)
loadingPhoto.cancel()
precondition(!loadingPhoto.finish(replacementPhoto))
let finalPhoto = loadingPhoto.begin()
precondition(loadingPhoto.finish(finalPhoto) && loadingPhoto.current == nil)
let fullDraft = String(repeating: "x", count: AgentDraft.messageLimit)
precondition(AgentDraft(fullDraft).canSend(loading: false))
precondition(!AgentDraft(fullDraft + "x").canSend(loading: false))
precondition(!AgentDraft("  \n", about: about, in: "Kept").canSend(loading: false))
let scopedDraft = AgentDraft(fullDraft, about: about, in: "Kept")
precondition(!scopedDraft.canSend(loading: false))
let boundaryDraft = AgentDraft(String(fullDraft.prefix(scopedDraft.limit)), about: about, in: "Kept")
precondition(boundaryDraft.canSend(loading: false) && boundaryDraft.message.unicodeScalars.count == 4000)
let composedDraft = AgentDraft(String(repeating: "e\u{301}", count: 2001))
precondition(composedDraft.count == 4002 && !composedDraft.canSend(loading: false))

let alphaList = RunList([open], project: "Alpha")
precondition(alphaList.toBuy.isEmpty && alphaList.covered.count == 1 && alphaList.needed == 4 && alphaList.bought == 4)
precondition(Project(name: "Alpha", parts: [open]).open == 0 && Project(name: "Beta", parts: [open]).open == 1)

// Build plans: plates share a line in plan order, trials stand apart, and print commands replay offline.
let mini = ProjectInfo(id: UUID(), name: "Mini")
func printedPart(_ id: String, need: Int, reserved: Int = 0) -> Part {
    var part = Part(id: id, name: id, code: "Mini5-" + id, spec: "", requirements: [
        .init(project: "Mini", quantity: need, lineID: UUID(), toBuy: need - reserved, incoming: 0, reserved: reserved,
              projectID: mini.id, revision: 1),
    ], purchased: reserved)
    part.metadata = Specifications(category: "printed", material: "PETG")
    return part
}
let paw = printedPart("Paw", need: 4, reserved: 1), gauge = printedPart("Gauge", need: 1)
let rim = printedPart("Rim", need: 4)
let buildPlan = BuildPlan(plates: [
    .init(id: "Test", name: "Test", material: "PETG", grams: 10, minutes: 20, trial: true,
          items: [.init(partID: "Gauge", quantity: 1), .init(partID: "Rim", quantity: 1)]),
    .init(id: "PawsA", name: "Paws A", material: "PETG", grams: 20, minutes: 40, items: [.init(partID: "Paw", quantity: 2)]),
    .init(id: "PawsB", name: "Paws B", material: "PETG", grams: 20, minutes: 40,
          items: [.init(partID: "Paw", quantity: 2), .init(partID: "Rim", quantity: 4)]),
], steps: [.init(id: "s1", phase: "Body", title: "Fit paws", parts: ["Paw", "bolt"]),
           .init(id: "s2", phase: "Body", title: "Close", parts: [])])
let built = Build(projectID: mini.id, revision: 1, plan: buildPlan)
var printer = OfflineState(workspace: Workspace(parts: [paw, gauge, rim], projects: [mini], builds: [built]))
var shop = Workshop(project: "Mini", build: built, parts: printer.projected.parts)
precondition(shop.orderedPlates.map(\.id) == ["Test", "PawsA", "PawsB"])
precondition(shop.plates[1].items[0].count == .init(need: 2, printed: 1, printing: 0))
precondition(shop.plates[2].items[0].count == .init(need: 2, printed: 0, printing: 0))
// The trial's rim is a test copy: never counted, never received.
precondition(shop.plates[0].items[1].count.printed == 0 && shop.finish(shop.plates[0]).count == 1)
precondition(shop.printed == .init(need: 9, printed: 1, printing: 0) && abs(shop.gramsLeft - 30) < 0.001)
precondition(RunList(printer.projected.parts.map { PartStatus(part: $0, queued: []) }, project: nil).isEmpty)
precondition(shop.nextStep?.id == "s1" && shop.steps[0].missing.map(\.id) == ["Paw"])
precondition(shop.phases.map(\.name) == ["Body"] && shop.phases[0].steps.map(\.id) == ["s1", "s2"])
// Start plate A: one order for the one paw left on it. Then finish it against that order.
let started = shop.start(shop.plates[1])
precondition(started.count == 1 && started[0].type == .order && started[0].quantity == "1")
printer.edits = started.map { QueuedEdit(command: $0, label: "Paws A", earlierPurchases: []) }
shop = Workshop(project: "Mini", build: built, parts: printer.projected.parts)
precondition(shop.plates[1].state == .printing && shop.plates[1].items[0].count.printing == 1)
let finished = shop.finish(shop.plates[1])
precondition(finished.count == 1 && finished[0].orderID == started[0].id && finished[0].quantity == "1")
printer.edits! += finished.map { QueuedEdit(command: $0, label: "Paws A", earlierPurchases: []) }
shop = Workshop(project: "Mini", build: built, parts: printer.projected.parts)
precondition(shop.plates[1].state == .done && shop.plates[2].state == .toPrint)
precondition(printer.projected.parts[0].orders?.isEmpty == true)
// Plate B finished without starting: received straight onto the lines.
let direct = shop.finish(shop.plates[2])
precondition(direct.map(\.lineID) == [paw.requirements[0].lineID, rim.requirements[0].lineID])
printer.edits! += direct.map { QueuedEdit(command: $0, label: "Paws B", earlierPurchases: []) }
printer.edits! += [LedgerCommand(type: .markStep, projectID: mini.id, step: "s1", done: true),
                 LedgerCommand(type: .markStep, projectID: mini.id, note: " Snug ", step: "s1")]
    .map { QueuedEdit(command: $0, label: "Step", earlierPurchases: []) }
let after = printer.projected
shop = Workshop(project: "Mini", build: after.builds![0], parts: after.parts)
precondition(shop.plates[2].state == .done && shop.printed.printed == 8 && shop.steps[0].missing.isEmpty)
precondition(shop.steps[0].progress == .init(done: true, note: "Snug") && shop.nextStep?.id == "s2")
// Stopping cancels the line's open orders, and the projection puts them back to print.
var stopping = OfflineState(workspace: Workspace(parts: [paw], projects: [mini], builds: [built]))
stopping.edits = Workshop(project: "Mini", build: built, parts: [paw]).start(
    Workshop(project: "Mini", build: built, parts: [paw]).plates[1]).map { QueuedEdit(command: $0, label: "", earlierPurchases: []) }
let printing = Workshop(project: "Mini", build: built, parts: stopping.projected.parts)
stopping.edits! += printing.stop(printing.plates[1]).map { QueuedEdit(command: $0, label: "", earlierPurchases: []) }
precondition(Workshop(project: "Mini", build: built, parts: stopping.projected.parts).plates[1].state == .toPrint)
// Installed copies are still printed and still in hand. A part two open steps share starts at none.
var fittable = after
for i in fittable.parts.indices { fittable.parts[i].installed = 0 }
fittable.parts[0].install(1, line: paw.requirements[0].lineID)
shop = Workshop(project: "Mini", build: after.builds![0], parts: fittable.parts)
precondition(shop.plates[2].state == .done && shop.printed.printed == 8 && shop.steps[0].missing.isEmpty)
precondition(shop.fittings(for: shop.steps[0]).map(\.suggested) == [3] && shop.fittings(for: shop.steps[0])[0].reserved == 3)
var twoSteps = after.builds![0].plan
twoSteps.steps[1].parts = ["Paw"]
shop = Workshop(project: "Mini", build: Build(projectID: mini.id, revision: 2, plan: twoSteps), parts: fittable.parts)
precondition(shop.fittings(for: shop.steps[0]).map(\.suggested) == [0])
precondition(Project(name: "Mini", parts: fittable.parts.map { PartStatus(part: $0, queued: []) }).fittings.map(\.suggested).sorted() == [3, 4])
let decoded = try JSONDecoder().decode(Build.self, from: Data(#"{"projectID":"\#(mini.id)","revision":1,"author":null,"plan":{"notes":"","plates":[{"id":"P","name":"P","material":"PETG","nozzle":"0.6","printer":null,"settings":{"walls":"2"},"grams":null,"minutes":null,"trial":false,"notes":"","items":[{"partID":"Paw","quantity":2}]}],"parts":[{"partID":"Paw","material":null,"nozzle":null,"settings":{},"notes":"","mesh":"Paw"}],"steps":[{"id":"s","phase":"P","title":"T","detail":"","parts":[],"view":"exploded"}]},"progress":{"s":{"done":true,"note":""}}}"#.utf8))
precondition(decoded.plan.plates[0].orderedSettings.first?.value == "2" && decoded.progress["s"]?.done == true)


// A printed part is work as soon as it's on the BOM, with no plan and nothing counted twice.
do {
    let sled = ProjectInfo(id: UUID(), name: "Sled")
    func printedPart(_ id: String, _ quantity: Int, reserved: Int = 0, incoming: Int = 0) -> Part {
        var part = Part(id: id, name: id, code: id, spec: "", requirements: [
            .init(project: "Sled", quantity: quantity, lineID: UUID(), toBuy: max(0, quantity - reserved - incoming), incoming: incoming,
                  reserved: reserved, projectID: sled.id, revision: 1)], purchased: reserved)
        part.metadata = Specifications(category: "printed", material: "PETG")
        return part
    }
    var needed = OfflineState(workspace: Workspace(parts: [printedPart("Runner", 4)], projects: [sled], builds: []))
    func now() -> (shop: Workshop, project: Project, run: RunList) {
        let status = needed.projected.parts.map { PartStatus(part: $0, queued: []) }
        return (Workshop.all(in: needed.projected)[0], Project(name: "Sled", parts: status), RunList(status, project: nil))
    }
    precondition(now().shop.build.revision == 0 && now().shop.loose[0].items[0].count == .init(need: 4))
    precondition(now().shop.loose[0].plate.material == "PETG" && now().shop.loose[0].state == .toPrint)
    precondition(now().project.open == 0 && now().project.unprinted == 1 && now().run.isEmpty && now().run.unprintedPieces == 4)
    // On the printer isn't printed.
    needed.edits = now().shop.start(now().shop.loose[0]).map { QueuedEdit(command: $0, label: "", earlierPurchases: []) }
    precondition(now().shop.loose[0].state == .printing && now().project.unprinted == 1 && now().run.unprintedPieces == 4)
    needed.edits! += now().shop.finish(now().shop.loose[0]).map { QueuedEdit(command: $0, label: "", earlierPurchases: []) }
    precondition(now().shop.loose.isEmpty && now().project.unprinted == 0 && now().shop.printed == .init(need: 4, printed: 4))
    // Run counts what the Print page counts, also with more on the printer than the line still needs.
    for part in [printedPart("Runner", 6, reserved: 1, incoming: 2), printedPart("Runner", 2, incoming: 4)] {
        let status = [PartStatus(part: part, queued: [])], run = RunList(status, project: "Sled")
        let count = Workshop(project: "Sled", build: Build(projectID: sled.id, revision: 1, plan: BuildPlan()), parts: [part]).printed
        precondition(run.unprintedPieces == count.need - count.printed)
        precondition(run.unprintedPieces == RunList(status, project: nil).unprintedPieces)
        precondition(run.unprintedPieces == Project(name: "Sled", parts: status).unprintedPieces)
    }
    // A plate prints two of six, so four are left over. The plate takes the finished and printing copies first.
    let plate = BuildPlan(plates: [.init(id: "A", name: "A", material: "PETG", items: [.init(partID: "Runner", quantity: 2)])])
    func loose(_ part: Part) -> Workshop.Count? {
        Workshop(project: "Sled", build: Build(projectID: sled.id, revision: 1, plan: plate), parts: [part]).loose.first?.items[0].count
    }
    precondition(loose(printedPart("Runner", 6)) == .init(need: 4))
    precondition(loose(printedPart("Runner", 6, reserved: 1, incoming: 2)) == .init(need: 4, printed: 0, printing: 1))
    precondition(loose(printedPart("Runner", 6, reserved: 5)) == .init(need: 4, printed: 3) && loose(printedPart("Runner", 2)) == nil)
    // A project that only buys has no Build page.
    var bought = printedPart("Bolt", 4)
    bought.metadata = Specifications(category: "mechanical")
    precondition(Workshop.all(in: Workspace(parts: [bought], projects: [sled], builds: [])).isEmpty)
}

// The 3D model: the cart that tools/make-model-fixture.py packs with the CLI.
let file = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let cart = try ModelBundle(file)
func named(_ name: String) -> [Int] { cart.pieces.indices.filter { cart.meshes[cart.pieces[$0].mesh].name == name } }
precondition(cart.meshes.count == 6 && cart.pieces.count == 11 && named("Wheel").count == 4)
for bad in [Data(), Data("PRM1".utf8), file.dropLast(40), Data("XXXX".utf8) + file.dropFirst(4)] {
    precondition((try? ModelBundle(bad)) == nil, "accepted a damaged bundle")
}
// An index past the last vertex must not be read.
var broken = file
broken.replaceSubrange(broken.count - 4..<broken.count, with: [0xff, 0xff, 0xff, 0xff])
precondition((try? ModelBundle(broken)) == nil)
func volume(_ g: ModelBundle.Geometry) -> Float {
    stride(from: 0, to: g.indices.count, by: 3).reduce(0) { sum, i in
        let (a, b, c) = (g.positions[Int(g.indices[i])], g.positions[Int(g.indices[i + 1])], g.positions[Int(g.indices[i + 2])])
        return sum + a.dot(b.cross(c)) / 6
    }
}
let deck = cart.geometry(cart.meshes[cart.pieces[0].mesh])
// Eight corners, each with three flat faces.
precondition(deck.positions.count == 24 && deck.indices.count == 36 && abs(volume(deck) - 160 * 80 * 8) < 20)
precondition(deck.normals.allSatisfy { abs($0.length - 1) < 0.001 && max(abs($0.x), abs($0.y), abs($0.z)) > 0.999 })
// A cylinder's side is smooth and its rims are sharp: one normal for the side and one for the end.
let tread = cart.geometry(cart.meshes[cart.pieces[named("Wheel")[0]].mesh])
precondition(tread.positions.count == 48 * 4)
let brackets = named("Bracket")
precondition(cart.pieces[brackets[0]].placement.isRigid && !cart.pieces[brackets[1]].placement.isRigid)
let mirrored = cart.geometry(cart.meshes[cart.pieces[brackets[1]].mesh], baking: cart.pieces[brackets[1]].placement)
precondition(volume(mirrored) > 2600 && mirrored.positions.allSatisfy { $0.y < 0.01 })
let turned = cart.pieces[named("Wheel")[0]]
precondition(turned.placement.isRigid && cart.bounds(of: turned, exploded: false).high.z > 44.9)

// The camera: a point's ray goes back through the point, and framing keeps every corner in view.
let whole = cart.bounds(of: cart.pieces.indices, exploded: false), apart = cart.bounds(of: cart.pieces.indices, exploded: true)
precondition(apart.radius > whole.radius)
var look = OrbitCamera(reach: whole.radius)
for aspect: Float in [0.5, 1.6] {
    for turn in 0..<12 {
        look.yaw = Float(turn) * 0.5
        look.pitch = -0.6 + Float(turn) * 0.15
        look.frame(whole, aspect: aspect, covered: 0.3)
        for corner in 0..<8 {
            let p = SIMD3<Float>(corner & 1 == 0 ? whole.low.x : whole.high.x, corner & 2 == 0 ? whole.low.y : whole.high.y,
                                 corner & 4 == 0 ? whole.low.z : whole.high.z)
            let at = look.project(p, aspect: aspect)
            precondition(abs(at.x) < 1 && at.y < 1 && at.y > -0.4, "a corner is hidden: \(at)")
        }
    }
}
let seen = look.project([10, 5, 33], aspect: 1.6), back = look.ray(x: seen.x, y: seen.y, aspect: 1.6)
let along = SIMD3<Float>(10, 5, 33) - back.origin
precondition((along.normalized - back.direction).length < 0.001)
// Panning keeps the target under the finger, and zooming stops at both ends.
var slid = look
slid.pan(x: 40, y: -30, height: 400)
let panned = slid.project(look.target, aspect: 1.6)
precondition(abs(panned.x - 40 / 200 / 1.6) < 0.001 && abs(panned.y - 30 / 200) < 0.001, "\(panned)")
slid.zoom(by: 1000); precondition(slid.distance == look.reach * 0.05)
slid.zoom(by: 0.0001); precondition(slid.distance == look.reach * 12)

// Picking: the cover from above, the battery once the cover is hidden, and the ground never.
let down = ModelRay(origin: [0, 0, 500], direction: [0, 0, -1])
precondition(cart.hit(down, exploded: false) { _ in true } == named("Cover")[0])
precondition(cart.hit(down, exploded: false) { !cart.pieces[$0].shell } == named("Battery")[0])
precondition(cart.hit(ModelRay(origin: [500, 500, 500], direction: [0, 0, -1]), exploded: false) { _ in true } == nil)
let fromSide = ModelRay(origin: [-50, -500, 20], direction: [0, 1, 0])
precondition(cart.hit(fromSide, exploded: false) { _ in true } == named("Wheel")[0])
precondition(cart.hit(ModelRay(origin: [66, -8, 500], direction: [0, 0, -1]), exploded: false) { $0 == brackets[1] } == brackets[1])

// Pieces against the project's parts.
func cartPart(_ id: String, _ code: String, need: Int, have: Int) -> Part {
    var part = Part(id: id, name: id, code: code, spec: "", requirements: [
        .init(project: "Cart", quantity: need, lineID: UUID(), toBuy: need - have, incoming: 0, reserved: have, projectID: mini.id, revision: 1)],
        purchased: have)
    part.metadata = Specifications(category: "printed")
    return part
}
let cartParts = [cartPart("deck", "cart-deck", need: 1, have: 1), cartPart("wheel", "Cart-Wheel", need: 4, have: 1)]
let cartPlan = BuildPlan(plates: [.init(id: "w", name: "Wheels", material: "TPU", items: [.init(partID: "wheel", quantity: 4)])],
                         parts: [.init(partID: "wheel", mesh: "Wheel")],
                         steps: [.init(id: "roll", phase: "Drive", title: "Fit the wheels", parts: ["wheel", "deck"], view: "exploded")])
let cartShop = Workshop(project: "Cart", build: Build(projectID: mini.id, revision: 1, plan: cartPlan), parts: cartParts)
let cartModel = ModelParts(cart, shop: cartShop, catalog: cartParts)
precondition(cartModel.bundleParts[0] == "deck" && cartModel.bundleParts[named("Cover")[0]] == nil)
// One wheel is printed, so the other three are drawn translucent.
precondition(cartModel.waiting == Set(named("Wheel").dropFirst()))
precondition(cartModel.pieces(.plate("w"), in: cartShop) == Set(named("Wheel")))
precondition(cartModel.pieces(.step("roll"), in: cartShop) == Set(named("Wheel") + [0]) && cartModel.pieces(nil, in: cartShop).isEmpty)
let plain = cartModel.looks(cart, view: .assembled, focus: []), inside = cartModel.looks(cart, view: .internals, focus: [])
precondition(plain[0] == .solid && plain[named("Wheel")[3]] == .waiting && inside[named("Cover")[0]] == nil)
let pointed = cartModel.looks(cart, view: .internals, focus: [named("Cover")[0]])
precondition(pointed[named("Cover")[0]] == .focus && pointed[0] == .faded)
// A 64-piece assembly with eight shell pieces. Count requested scene changes,
// independent of the simulator's renderer and animation timing.
do {
    var states = Array(repeating: ModelPieceState(), count: 64)
    func changes(_ view: ModelView, dark: Bool = false) -> (Int, Int, Int) {
        var visibility = 0, repaints = 0, moves = 0
        for i in states.indices {
            let change = states[i].update(look: view == .internals && i < 8 ? nil : .solid,
                                          dark: dark, exploded: view == .exploded)
            if change.visibility { visibility += 1 }
            if change.repaint { repaints += 1 }
            if change.move { moves += 1 }
        }
        return (visibility, repaints, moves)
    }
    precondition(changes(.assembled) == (0, 64, 0))
    precondition(changes(.exploded) == (0, 0, 64))
    precondition(changes(.internals) == (8, 0, 64))
    precondition(changes(.assembled) == (8, 0, 0))
    precondition(changes(.assembled) == (0, 0, 0))
    precondition(changes(.internals, dark: true) == (8, 56, 0))
    precondition(changes(.exploded, dark: true) == (8, 8, 64))
    let selection = states[0].update(look: .focus, dark: true, exploded: true)
    precondition(selection.repaint && !selection.visibility && !selection.move)
    precondition(changes(.exploded, dark: true) == (0, 1, 0))
}
let served = try JSONDecoder().decode(Build.self, from: Data(#"{"projectID":"\#(mini.id)","revision":1,"plan":{"notes":"","plates":[],"parts":[],"steps":[]},"progress":{},"model":{"sha256":"ab","size":9,"meshes":1,"instances":2,"author":null}}"#.utf8))
precondition(served.model?.instances == 2 && decoded.model == nil)

// Money: typed with either separator, never rounded, never added across currencies.
precondition(["12,5", " 12.50 ", "007", "0,0005", ".5", "3."].map(Money.plain) == ["12.5", "12.50", "7", "0.0005", "0.5", "3"])
precondition(["", ",", "1.250,00", "12,34567", "-1", "1e3", "٣", "1 2"].allSatisfy { Money.plain($0) == nil })
let turkish = Locale(identifier: "tr_TR")
precondition(Money.format(Decimal(string: "1240.5")!, "TRY", locale: turkish).contains("1.240,50"))
func pricedPart(_ id: String, need: Int, price: PartPrice? = nil, spent: [Spending]? = nil, category: String = "mechanical") -> PartStatus {
    PartStatus(part: Part(id: id, name: id, code: id, spec: "", requirements: [
        .init(project: "Cart", quantity: need, lineID: UUID(), toBuy: need, incoming: 0, reserved: 0, spent: spent)],
        purchased: 0, metadata: Specifications(category: category), price: price), queued: [])
}
let cost = ProjectCost(Project(name: "Cart", parts: [
    pricedPart("A", need: 4, price: PartPrice(amount: "2.5", currency: "TRY"), spent: [Spending(currency: "EUR", amount: "0.1", pieces: 1)]),
    pricedPart("B", need: 1, spent: [Spending(currency: "TRY", amount: "0.2", pieces: 1)]),
    pricedPart("C", need: 2), pricedPart("D", need: 2, category: "printed"),
    pricedPart("E", need: 2, price: PartPrice(amount: "0.05", currency: "EUR"), category: "printed")]))
precondition(cost.paid == ["EUR": Money.decimal("0.1")!, "TRY": Money.decimal("0.2")!])
precondition(cost.estimated == ["TRY": Money.decimal("7.5")!, "EUR": Money.decimal("0.1")!])
precondition(cost.total == ["TRY": Money.decimal("7.7")!, "EUR": Money.decimal("0.2")!])
precondition(cost.unpriced.map(\.id) == ["C"] && cost.priced == 3 && cost.counted == 4)
let quoted = PartPrice(amount: "1", currency: "EUR", url: "https://shop.example.org/x?v=1", at: "2026-11-01T10:00:00.5+00:00")
precondition(quoted.link != nil && PartPrice(amount: "1", currency: "EUR", url: "http://shop.example.org").link == nil)
precondition(quoted.stale(now: quoted.date!.addingTimeInterval(31 * 86_400)) && !quoted.stale(now: quoted.date!.addingTimeInterval(86_400)))

// Inventory: what is on hand, then narrower. Parts nobody has yet are listed only on request. Tokens and the menu are
// the same choices.
let shelfPart = NewPart(name: "Hub", code: "Mini-Hub", spec: "", category: "printed", tags: ["Wheel"])
var shelf = OfflineState(workspace: Workspace(parts: [pricedPart("A", need: 4).part], projects: []))
let shelve = LedgerCommand(type: .addStock, part: shelfPart, quantity: "2", paid: "1.6", currency: "EUR")
let shelved = shelve.id.uuidString.lowercased()
shelf.edits = [shelve, LedgerCommand(type: .tagPart, partID: shelved, add: ["spare", "wheel"], remove: []),
               LedgerCommand(type: .tagPart, partID: "A", add: ["M3"]),
               LedgerCommand(type: .setPrice, partID: "A", price: PartPrice(amount: "2", currency: "EUR")),
               LedgerCommand(type: .setPaid, receiptID: shelve.id)]
    .map { QueuedEdit(command: $0, label: "Test", earlierPurchases: []) }
let onShelf = shelf.projected.parts
precondition(onShelf.count == 2 && onShelf[1].tagNames == ["Wheel", "spare"] && onShelf[1].freePieces == 2)
precondition(onShelf[0].price?.amount == "2" && onShelf[1].lots?[0].paid == nil && onShelf[1].onHand == 2)
func shown(_ filter: InventoryFilter, _ query: String = "") -> [String] {
    onShelf.map { PartStatus(part: $0, queued: []) }.filter { filter.matches($0, query: query) }.map(\.part.code)
}
precondition(shown(InventoryFilter()) == ["Mini-Hub"] && shown(InventoryFilter(stock: .free)) == ["Mini-Hub"])
precondition(shown(InventoryFilter(missing: true)) == ["A", "Mini-Hub"] && shown(InventoryFilter(stock: .free, missing: true)) == ["Mini-Hub"])
// A purchase that hasn't synced is on hand already.
precondition(InventoryFilter().matches(PartStatus(part: onShelf[0], queued: [Purchase(partID: "A", quantity: 1)])))
precondition(shown(InventoryFilter(missing: true, kind: .notPrinted)) == ["A"] && shown(InventoryFilter(kind: .notPrinted)).isEmpty && shown(InventoryFilter(kind: .printed)) == ["Mini-Hub"])
precondition(shown(InventoryFilter(), "spar") == ["Mini-Hub"] && shown(InventoryFilter(stock: .onOrder)).isEmpty)
precondition(shown(InventoryFilter(tags: ["wheel", "spare"])) == ["Mini-Hub"] && shown(InventoryFilter(tags: ["wheel", "M3"])).isEmpty)
var narrowed = InventoryFilter(stock: .free)
narrowed.tokens = [.kind(.printed), .tag("Wheel"), .kind(.electronic)]
precondition(narrowed == InventoryFilter(stock: .free, kind: .electronic, tags: ["Wheel"]) && narrowed.tokens.count == 2)
// An unset payment or price is left out of the request, which the server reads as clearing it.
let clearing = String(decoding: try JSONEncoder().encode(LedgerCommand(type: .setPaid, receiptID: shelve.id)), as: UTF8.self)
precondition(!clearing.contains("paid") && !clearing.contains("price"))

print("Passed receipt date, refused purchase, offline projection, revision, conflict, project allocation, legacy cache and CSV, rename, delete, proposal, relay transcript, expedition, reminder, use-stock, stock-first, borrow, installed parts, per-project Run, build plan, 3D model, price, cost, tag and inventory filter checks")
