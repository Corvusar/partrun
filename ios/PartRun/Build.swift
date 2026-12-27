import Foundation

/// How to print and assemble one project, as its agent wrote it. Quantities stay on the BOM lines.
struct BuildPlan: Codable, Equatable {
    struct Item: Codable, Equatable {
        let partID: String
        let quantity: Int
    }

    struct Plate: Codable, Equatable, Identifiable {
        let id: String
        let name: String
        let material: String
        var nozzle: String?
        var printer: String?
        var settings: [String: String] = [:]
        var grams: Double?
        var minutes: Double?
        /// A fit test, printed and checked before the production plates.
        var trial = false
        var notes = ""
        let items: [Item]

        /// Settings in a stable order. The server keeps names, not their order.
        var orderedSettings: [(name: String, value: String)] {
            settings.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { ($0.key, $0.value) }
        }
    }

    struct PrintSpec: Codable, Equatable {
        let partID: String
        var material: String?
        var nozzle: String?
        var settings: [String: String] = [:]
        var notes = ""
        var mesh: String?
    }

    struct Step: Codable, Equatable, Identifiable {
        let id: String
        let phase: String
        let title: String
        var detail = ""
        var parts: [String] = []
        var view = "assembled"
    }

    var notes = ""
    var plates: [Plate] = []
    var parts: [PrintSpec] = []
    var steps: [Step] = []
}

struct Build: Codable, Equatable, Identifiable {
    struct Progress: Codable, Equatable {
        var done = false
        var note = ""
    }

    /// The 3D model the agent uploaded. The app fetches it once per `sha256`.
    struct Model: Codable, Equatable {
        let sha256: String
        let size: Int
        let meshes: Int
        let instances: Int
        var author: String?
        /// False once the server has dropped its copy. Older servers leave both out.
        var stored: Bool?
        /// Whether the server knows that an iPhone has it.
        var kept: Bool?
    }

    let projectID: UUID
    let revision: Int
    var author: String?
    let plan: BuildPlan
    /// The engineer's ticks and notes, by step ID. Trial plates use `trial.` and the plate's ID.
    var progress: [String: Progress] = [:]
    var model: Model?

    var id: UUID { projectID }

    /// Step IDs are at most 64 characters.
    static func trialKey(_ plate: BuildPlan.Plate) -> String { "trial." + plate.id.prefix(58) }
}

/// One project's printing and assembly, read from its plan and its BOM lines.
/// A printed copy is a piece the line holds, reserved or installed. A copy being printed is an open order.
struct Workshop: Equatable {
    struct Count: Equatable {
        var need = 0
        var printed = 0
        var printing = 0
        var left: Int { max(0, need - printed - printing) }
    }

    enum PlateState: Equatable { case toPrint, printing, done }

    struct PlateItem: Equatable, Identifiable {
        let part: Part
        /// This plate's share of the part, after earlier plates in the plan.
        var count: Count
        var line: Part.Requirement?
        var id: String { part.id }
    }

    struct PlateStatus: Equatable, Identifiable {
        let plate: BuildPlan.Plate
        let items: [PlateItem]
        let state: PlateState
        var id: String { plate.id }
        /// The share of the plate's filament and time still to print, by pieces.
        var leftFraction: Double {
            let total = items.reduce(0) { $0 + $1.count.need }
            return total == 0 ? 0 : Double(items.reduce(0) { $0 + $1.count.left + $1.count.printing }) / Double(total)
        }
    }

    struct StepPart: Equatable, Identifiable {
        let part: Part
        /// This project's line, when the project needs the part.
        let line: Part.Requirement?
        var id: String { part.id }
        var inHand: Bool { line.map { $0.held >= $0.quantity } ?? true }
    }

    struct StepStatus: Equatable, Identifiable {
        let step: BuildPlan.Step
        let progress: Build.Progress
        let parts: [StepPart]
        var id: String { step.id }
        /// Parts this project needs that aren't all in hand yet.
        var missing: [Part] { parts.filter { !$0.inHand }.map(\.part) }
    }

    struct Phase: Equatable, Identifiable {
        let name: String
        var steps: [StepStatus]
        var id: String { name }
    }

    let project: String
    let build: Build
    let plates: [PlateStatus]
    /// Printed parts no plate covers, each as a plate of its own, until they are printed.
    let loose: [PlateStatus]
    let steps: [StepStatus]
    /// The steps by phase, in the order the plan first uses each phase.
    let phases: [Phase]
    /// Printed parts this project needs, with what is printed and printing.
    let printed: Count

    init(project: String, build: Build, parts: [Part]) {
        self.project = project
        self.build = build
        let byID = Dictionary(parts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func line(_ part: Part) -> Part.Requirement? { part.requirements.first { $0.project == project } }
        func count(_ line: Part.Requirement?) -> Count {
            guard let line else { return Count() }
            let printed = min(line.quantity, line.held)
            return Count(need: line.quantity, printed: printed, printing: min(line.quantity - printed, line.incoming ?? 0))
        }
        // Production plates share each line in plan order: earlier plates are printed first.
        var pool = [String: Count]()
        var production = Set<String>()
        for plate in build.plan.plates where !plate.trial {
            for item in plate.items { production.insert(item.partID) }
        }
        plates = build.plan.plates.map { plate in
            let items = plate.items.compactMap { item -> PlateItem? in
                guard let part = byID[item.partID] else { return nil }
                let mine = line(part)
                if plate.trial {
                    // A trial copy of a production part counts toward nothing; a test coupon is its own line.
                    let coupon = !production.contains(part.id)
                    let total = count(mine)
                    let done = coupon ? min(item.quantity, total.printed) : 0
                    let busy = coupon ? min(item.quantity - done, total.printing) : 0
                    return PlateItem(part: part, count: Count(need: item.quantity, printed: done, printing: busy), line: mine)
                }
                var left = pool[part.id] ?? count(mine)
                let printed = min(item.quantity, left.printed)
                let printing = min(item.quantity - printed, left.printing)
                left.printed -= printed
                left.printing -= printing
                pool[part.id] = left
                return PlateItem(part: part, count: Count(need: item.quantity, printed: printed, printing: printing), line: mine)
            }
            let state: PlateState
            if plate.trial {
                state = build.progress[Build.trialKey(plate)]?.done == true ? .done
                    : items.contains { $0.count.printing > 0 } ? .printing : .toPrint
            } else {
                state = items.allSatisfy { $0.count.left == 0 && $0.count.printing == 0 } ? .done
                    : items.contains { $0.count.printing > 0 } ? .printing : .toPrint
            }
            return PlateStatus(plate: plate, items: items, state: state)
        }
        // What the plates print, by part. A test coupon counts, a trial copy of a production part doesn't.
        var planned = [String: Int]()
        for plate in build.plan.plates {
            for item in plate.items where !plate.trial || !production.contains(item.partID) {
                planned[item.partID, default: 0] += item.quantity
            }
        }
        loose = parts.filter(\.isPrinted).compactMap { part in
            guard let mine = line(part) else { return nil }
            let total = count(mine), onPlates = planned[part.id] ?? 0
            let need = total.need - onPlates
            // The plates count finished and printing copies first.
            let printed = max(0, total.printed - onPlates)
            let printing = max(0, total.printing - max(0, onPlates - total.printed))
            guard need > 0, printed < need else { return nil }
            let spec = build.plan.parts.first { $0.partID == part.id }
            return PlateStatus(plate: .init(id: part.id, name: part.name, material: spec?.material ?? part.metadata?.material ?? "",
                                            items: [.init(partID: part.id, quantity: need)]),
                               items: [PlateItem(part: part, count: Count(need: need, printed: printed, printing: printing), line: mine)],
                               state: printing > 0 ? .printing : .toPrint)
        }
        steps = build.plan.steps.map { step in
            StepStatus(step: step, progress: build.progress[step.id] ?? .init(),
                       parts: step.parts.compactMap { id in byID[id].map { StepPart(part: $0, line: line($0)) } })
        }
        phases = steps.reduce(into: []) { phases, status in
            if let i = phases.firstIndex(where: { $0.name == status.step.phase }) {
                phases[i].steps.append(status)
            } else {
                phases.append(Phase(name: status.step.phase, steps: [status]))
            }
        }
        printed = parts.filter(\.isPrinted).reduce(into: Count()) { total, part in
            let c = count(line(part))
            total.need += c.need
            total.printed += c.printed
            total.printing += c.printing
        }
    }

    /// One per live project with a plan or a printed part. A project without a plan gets an empty one, at revision 0.
    static func all(in workspace: Workspace) -> [Workshop] {
        (workspace.projects ?? []).compactMap { project in
            let saved = workspace.builds?.first { $0.projectID == project.id }
            guard saved != nil || workspace.parts.contains(where: { part in
                part.isPrinted && part.requirements.contains { $0.project == project.name }
            }) else { return nil }
            return Workshop(project: project.name, build: saved ?? Build(projectID: project.id, revision: 0, plan: BuildPlan()),
                            parts: workspace.parts)
        }.sorted { $0.project.localizedStandardCompare($1.project) == .orderedAscending }
    }

    /// Trials first: they decide whether the production plates are worth printing.
    var orderedPlates: [PlateStatus] { plates.filter(\.plate.trial) + plates.filter { !$0.plate.trial } }
    var nextStep: StepStatus? { steps.first { !$0.progress.done } }
    var stepsDone: Int { steps.count { $0.progress.done } }
    var gramsLeft: Double { plates.filter { !$0.plate.trial }.reduce(0) { $0 + ($1.plate.grams ?? 0) * $1.leftFraction } }
    var minutesLeft: Double { plates.filter { !$0.plate.trial }.reduce(0) { $0 + ($1.plate.minutes ?? 0) * $1.leftFraction } }

    func spec(_ partID: String) -> BuildPlan.PrintSpec? { build.plan.parts.first { $0.partID == partID } }

    /// The step's parts on the shelf. A part that another open step uses too starts at none,
    /// because the plan doesn't say how many each step takes.
    func fittings(for status: StepStatus) -> [Fitting] {
        let elsewhere = Set(steps.filter { $0.id != status.id && !$0.progress.done }.flatMap(\.step.parts))
        return status.parts.compactMap { Fitting($0.part, line: $0.line, suggested: !elsewhere.contains($0.part.id)) }
    }

    // Commands

    /// Start printing what is left on the plate: an order on each line.
    func start(_ plate: PlateStatus) -> [LedgerCommand] {
        plate.items.compactMap { item in
            guard let line = item.line, let id = line.lineID, let revision = line.revision else { return nil }
            let quantity = min(item.count.left, line.toBuy ?? 0)
            guard quantity > 0 else { return nil }
            return LedgerCommand(type: .order, lineID: id, baseRevision: revision, quantity: String(quantity))
        }
    }

    /// The plate came off the printer: what was printing arrives, and so does anything never started.
    func finish(_ plate: PlateStatus) -> [LedgerCommand] {
        plate.items.flatMap { item -> [LedgerCommand] in
            if plate.plate.trial && production(item.part.id) { return [] }
            return Self.printed(item.part, line: item.line, quantity: item.count.printing + item.count.left, project: project)
        }
    }

    /// Stop printing the plate: its open orders are cancelled. Orders are per line, so this
    /// also stops another plate printing the same part.
    func stop(_ plate: PlateStatus) -> [LedgerCommand] {
        let parts = Set(plate.items.filter { $0.count.printing > 0 }.map(\.part.id))
        return plate.items.filter { parts.contains($0.part.id) }.flatMap { item in
            (item.part.orders ?? []).filter { $0.project == project && $0.remaining > 0 }
                .map { LedgerCommand(type: .cancel, orderID: $0.id) }
        }
    }

    private func production(_ partID: String) -> Bool {
        build.plan.plates.contains { !$0.trial && $0.items.contains { $0.partID == partID } }
    }

    /// Printed copies of one part: against the line's open orders first, then the line itself.
    static func printed(_ part: Part, line: Part.Requirement?, quantity: Int, project: String) -> [LedgerCommand] {
        guard quantity > 0, let line, let lineID = line.lineID else { return [] }
        var left = quantity
        var commands: [LedgerCommand] = []
        for order in (part.orders ?? []).filter({ $0.project == project && $0.remaining > 0 }) where left > 0 {
            let take = min(left, order.remaining)
            commands.append(LedgerCommand(type: .receive, partID: part.id, quantity: String(take), orderID: order.id))
            left -= take
        }
        if left > 0 {
            commands.append(LedgerCommand(type: .receive, partID: part.id, lineID: lineID, quantity: String(left)))
        }
        return commands
    }
}

extension Part {
    var isPrinted: Bool { metadata?.category == "printed" }
}
