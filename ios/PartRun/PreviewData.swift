#if DEBUG
import Foundation

extension Part {
    static let samples = sample(bearing: 0, bolt: 0, connector: 0)

    static func sample(bearing: Int, bolt: Int, connector: Int) -> [Part] {
        [
            Part(id: "bearing", name: "Sealed bearing", code: "608-2RS", spec: "8 × 22 × 7 mm · 2RS seal",
                 requirements: [.init(project: "CNC Prototype", quantity: 1), .init(project: "Robot V2", quantity: 3)],
                 purchased: bearing),
            Part(id: "bolt", name: "Socket head bolt", code: "M5 × 25", spec: "M5 thread · 25 mm length",
                 requirements: [.init(project: "Robot V2", quantity: 8)], purchased: bolt),
            Part(id: "connector", name: "Connector", code: "XT60", spec: "2 pin · solder cup",
                 requirements: [.init(project: "CNC Prototype", quantity: 4)], purchased: connector),
        ]
    }
}

extension AppModel {
    static var preview: AppModel {
        AppModel(preview: OfflineState(workspace: Workspace(parts: Part.sample(bearing: 1, bolt: 8, connector: 0)),
                                       syncedAt: .now))
    }

    /// A small printed build: one trial, two plates, three steps.
    static var buildPreview: AppModel {
        let mini = ProjectInfo(id: UUID(), name: "Companion Mini")
        func printed(_ id: String, _ name: String, need: Int, reserved: Int, incoming: Int, material: String) -> Part {
            var part = Part(id: id, name: name, code: "Mini5-" + id, spec: "", requirements: [
                .init(project: mini.name, quantity: need, lineID: UUID(), toBuy: need - reserved - incoming,
                      incoming: incoming, reserved: reserved, projectID: mini.id, revision: 1, reference: nil),
            ], purchased: reserved)
            part.metadata = Specifications(category: "printed", material: material)
            part.installed = 0
            return part
        }
        let parts = [printed("Tyre", "Tyre", need: 4, reserved: 1, incoming: 3, material: "TPU 95A"),
                     printed("Rim", "Rim", need: 4, reserved: 4, incoming: 0, material: "PETG"),
                     printed("Gauge", "Bore gauge", need: 1, reserved: 0, incoming: 0, material: "PETG")]
        let plan = BuildPlan(notes: "A1 mini, 0.6 mm, textured PEI.", plates: [
            .init(id: "Test", name: "Test", material: "PETG", nozzle: "0.6", settings: ["walls": "3", "infill": "30%"],
                  grams: 10.8, minutes: 26.3, trial: true, notes: "Check the bore gauge first.",
                  items: [.init(partID: "Gauge", quantity: 1)]),
            .init(id: "Rims", name: "Rims", material: "PETG", nozzle: "0.6", printer: "A1 mini",
                  settings: ["walls": "2", "infill": "15%"], grams: 21.2, minutes: 46.2, items: [.init(partID: "Rim", quantity: 4)]),
            .init(id: "Tyres", name: "Tyres", material: "TPU 95A", nozzle: "0.6",
                  settings: ["walls": "2", "infill": "0%"], grams: 23.6, minutes: 109.9, items: [.init(partID: "Tyre", quantity: 4)]),
        ], parts: [.init(partID: "Tyre", notes: "Check all 18 windows are open.")], steps: [
            .init(id: "legs", phase: "Mechanical build", title: "Fit the motors into the legs", parts: []),
            .init(id: "wheels", phase: "Mechanical build", title: "Stretch the tyres onto the rims",
                  detail: "Over the 51.3 mm lip onto the 50 mm seat.", parts: ["Tyre", "Rim"], view: "exploded"),
            .init(id: "power", phase: "Power", title: "Seat the pack", parts: []),
        ])
        let build = Build(projectID: mini.id, revision: 2, author: "Codex", plan: plan,
                          progress: ["legs": .init(done: true, note: "Front pair snug")])
        return AppModel(preview: OfflineState(workspace: Workspace(parts: parts, projects: [mini], builds: [build],
                                                                     features: ["prices", "tags", "recovery"]),
                                              syncedAt: .now))
    }

    /// A part with an order, a partly reserved receipt and one waiting for review.
    static var inventoryPreview: AppModel {
        let cnc = ProjectInfo(id: UUID(), name: "CNC Prototype"), robot = ProjectInfo(id: UUID(), name: "Robot V2")
        var bearing = Part(id: "bearing", name: "Sealed bearing", code: "608-2RS", spec: "8 × 22 × 7 mm · 2RS seal",
            requirements: [
                .init(project: cnc.name, quantity: 4, lineID: UUID(), toBuy: 2, incoming: 2, reserved: 0,
                      projectID: cnc.id, revision: 1, reference: "Spindle, sheet 2"),
                .init(project: robot.name, quantity: 3, lineID: UUID(), toBuy: 1, incoming: 0, reserved: 1, installed: 1,
                      projectID: robot.id, revision: 3, reference: "Wheel hub"),
            ], purchased: 5)
        bearing.needsReview = true
        bearing.installed = 1
        bearing.metadata = Specifications(category: "mechanical", manufacturer: "SKF", material: "Steel")
        bearing.price = PartPrice(amount: "85.5", currency: "TRY", url: "https://shop.example.org/608", at: "2026-12-14T10:00:00+00:00", by: "codex")
        bearing.tags = [PartTag(name: "spindle"), PartTag(name: "M8 shaft", by: "codex")]
        bearing.requirements[1].spent = [Spending(currency: "TRY", amount: "160", pieces: 2)]
        bearing.orders = [OpenOrder(id: UUID(), project: cnc.name, quantity: 5, remaining: 2)]
        bearing.lots = [
            Lot(id: UUID(), quantity: 3, free: 1, received: "2026-12-14T17:57:08.123456+00:00", review: false,
                installed: 1, paid: "240", currency: "TRY"),
            Lot(id: UUID(), quantity: 2, free: 2, received: "2026-12-12T09:30:00+00:00", review: true),
        ]
        return AppModel(preview: OfflineState(workspace: Workspace(parts: [bearing], projects: [cnc, robot],
                                                                     features: ["prices", "tags", "recovery"]),
                                              syncedAt: .now))
    }

    /// A connected computer mid-conversation: an answered turn, an open question and approval, a proposal.
    static var agentPreview: AppModel {
        let base = inventoryPreview.state
        let cnc = base.workspace.projects![0]
        let binding = ThreadBinding(id: UUID(), projectID: cnc.id, project: cnc.name, agent: "codex",
                                    label: "Spindle redesign")
        let host = Workstation(id: UUID(), name: "Lab iMac", online: true, seen: nil, bindings: [binding])
        let first = UUID(), second = UUID(), third = UUID()
        let soon = Date.now.addingTimeInterval(420).formatted(.iso8601)
        var seq = 0
        func event(_ message: UUID, _ kind: String, _ body: RelayEvent.Body) -> RelayEvent {
            seq += 1
            return RelayEvent(seq: seq, projectID: cnc.id, bindingID: binding.id, messageID: message, kind: kind,
                              body: body, at: "2026-12-16T09:00:00+00:00")
        }
        let question = AskQuestion(id: "bore", header: "Bearing seat", question: "Press fit or slip fit for the 608 seat?",
                                   options: [AskOption(label: "Press fit", description: "0.02 mm interference"),
                                             AskOption(label: "Slip fit", description: "Easier to service")],
                                   other: true)
        var relay = RelayCache(hosts: [host])
        let recently = Date.now.addingTimeInterval(-7200).formatted(.iso8601)
        relay.computers = [
            Computer(id: UUID(), name: "Lab iMac", seen: recently, expires: soon, access: true, messages: true,
                     hostID: host.id, online: true),
            Computer(id: UUID(), name: "Bench laptop", seen: recently, expires: soon, access: true, messages: false,
                     hostID: nil, online: false),
        ]
        relay.events = [
            event(first, "message", .init(text: "Which bearing does the spindle use?", photo: false)),
            event(first, "status", .init(state: "completed")),
            event(first, "activity", .init(item: "command", status: "completed")),
            event(first, "agent", .init(text: "The spindle uses two **608-2RS** bearings, see `spindle/BOM.md`.")),
            event(second, "message", .init(text: "Check the seat tolerance against this photo.", photo: true)),
            event(second, "status", .init(state: "running")),
            event(second, "request", .init(requestID: UUID(), type: "question", expires: soon, questions: [question])),
            event(second, "request", .init(requestID: UUID(), type: "command", expires: soon,
                                           command: "python tools/tolerance.py spindle", folder: "cad")),
            event(third, "message", .init(text: "Then update the BOM.", photo: false)),
            event(third, "status", .init(state: "waiting")),
        ]
        relay.cursor = seq
        relay.outbox = [QueuedMessage(projectID: cnc.id, bindingID: binding.id, text: "And the housing screws?")]
        var state = base
        state.relay = relay
        state.workspace.proposals = [
            Proposal(id: UUID(), projectID: cnc.id, project: cnc.name, author: "codex", reference: "Spindle, sheet 2",
                     quantity: 6, current: 4, code: "608-2RS", name: "Sealed bearing", action: "change",
                     replaces: nil, stale: false),
        ]
        return AppModel(preview: state)
    }

    /// Two stops planned: the first has the bearings, the second is done.
    static var expeditionPreview: AppModel {
        var state = inventoryPreview.state
        state.workspace.parts += [Part.samples[1], Part.samples[2]]
        let karakoy = Shop(id: UUID(), name: "Karaköy Rulman", address: "Kemankeş Karamustafa Paşa, Kemankeş Cd. No:12, Beyoğlu",
                           latitude: 41.0236, longitude: 28.9772, note: "Closes at 18:00")
        let perpa = Shop(id: UUID(), name: "Perpa Elektronik", address: "Perpa Ticaret Merkezi, Okmeydanı, Şişli",
                         latitude: nil, longitude: nil, note: "")
        let spare = Shop(id: UUID(), name: "Tünel Hırdavat", address: "Galip Dede Cd., Beyoğlu", latitude: nil, longitude: nil, note: "")
        state.workspace.shops = [karakoy, perpa, spare]
        state.workspace.stops = [RunStop(shopID: karakoy.id, partIDs: ["bearing", "bolt"]),
                                 RunStop(shopID: perpa.id, partIDs: ["connector"], visited: true)]
        return AppModel(preview: state)
    }

    static var refusedPreview: AppModel {
        var purchase = Purchase(partID: "bearing", quantity: 2, code: "608-2RS")
        purchase.rejected = true
        return AppModel(preview: OfflineState(workspace: Workspace(parts: Part.samples), pending: [purchase],
                                              syncedAt: .now))
    }

    static var offlinePreview: AppModel {
        AppModel(preview: OfflineState(workspace: Workspace(parts: Part.samples),
                                       pending: [Purchase(partID: "bearing", quantity: 2)],
                                       syncedAt: .now.addingTimeInterval(-90_000)), connected: false)
    }

    static var coveredPreview: AppModel {
        AppModel(preview: OfflineState(workspace: Workspace(parts: Part.sample(bearing: 4, bolt: 8, connector: 4)),
                                       syncedAt: .now))
    }
}
#endif
