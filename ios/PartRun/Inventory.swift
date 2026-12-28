import Foundation

struct ProjectInfo: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
}

struct Specifications: Codable, Equatable {
    var category: String?
    var manufacturer: String?
    var material: String?
    var dimensions: String?
    var package: String?
    var value: String?

    var summary: String {
        [manufacturer, material, dimensions, package, value].compactMap { $0 }.joined(separator: " · ")
    }
}

struct NewPart: Codable, Equatable {
    let name: String
    let code: String
    let spec: String
    let category: String
    var manufacturer: String?
    var material: String?
    var dimensions: String?
    var package: String?
    var value: String?
    var price: PartPrice?
    var tags: [String]?

    var metadata: Specifications {
        Specifications(category: category, manufacturer: manufacturer, material: material,
                       dimensions: dimensions, package: package, value: value)
    }
}

struct Lot: Codable, Identifiable, Equatable {
    let id: UUID
    let quantity: Int
    var free: Int
    let received: String
    let review: Bool
    /// Pieces of this receipt that are built in. It can't be reversed while there are any.
    var installed: Int?
    /// What the whole receipt cost.
    var paid: String?
    var currency: String?

    /// PostgreSQL leaves out the fraction when it is zero.
    var receivedAt: Date? {
        (try? Date(received, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(received, strategy: .iso8601))
    }
}

struct OpenOrder: Codable, Identifiable, Equatable {
    let id: UUID
    let project: String
    let quantity: Int
    let remaining: Int
}

struct LedgerCommand: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case project, addLine, editLine, order, receive, allocate, cancel, reverse
        case renameProject, deleteProject, approve, reject
        case saveShop, deleteShop, planRun, useStock, borrow, markStep, install, uninstall
        case addStock, setPrice, setPaid, tagPart
    }
    var id = UUID()
    let type: Kind
    var name: String?
    var projectID: UUID?
    var partID: String?
    var part: NewPart?
    var lineID: UUID?
    var baseRevision: Int?
    var quantity: String?
    var reference: String?
    var orderID: UUID?
    var receiptID: UUID?
    var stockOnly: Bool?
    var reason: String?
    var proposalID: UUID?
    var shopID: UUID?
    var address: String?
    var latitude: Double?
    var longitude: Double?
    var note: String?
    var stops: [RunStop]?
    /// addLine only: reserve free stock for the new line.
    var useStock: Bool?
    /// useStock: limit to these lines.
    var lineIDs: [UUID]?
    /// borrow: the line that gives up its reservation.
    var fromLineID: UUID?
    /// markStep: the step's ID, and its tick. `note` carries its note.
    var step: String?
    var done: Bool?
    /// setPrice: the new estimate. Left out, it clears the old one.
    var price: PartPrice?
    /// receive, addStock and setPaid: what the whole receipt cost. setPaid without them clears it.
    var paid: String?
    var currency: String?
    /// tagPart
    var add: [String]?
    var remove: [String]?
}

struct QueuedEdit: Codable, Equatable {
    var command: LedgerCommand
    let label: String
    // Preserve user order between the existing undoable purchase queue and edits.
    let earlierPurchases: [UUID]
    var rejected = false
}

extension OfflineState {
    /// Rebuild the visible BOM from the last server response and local edits.
    /// Inventory movements stay pending until confirmed by PostgreSQL.
    var projected: Workspace {
        var result = workspace
        for edit in edits ?? [] {
            if edit.rejected { break }
            let cmd = edit.command
            let count = Int(cmd.quantity ?? "") ?? 0
            switch cmd.type {
            case .project:
                result.projects?.append(ProjectInfo(id: cmd.id, name: cmd.name ?? ""))
            case .addLine:
                guard let project = result.projects?.first(where: { $0.id == cmd.projectID }) else { continue }
                let id = cmd.partID ?? cmd.id.uuidString.lowercased()
                if let p = cmd.part {
                    result.parts.append(Part(id: id, new: p, purchased: 0))
                }
                if let i = result.parts.firstIndex(where: { $0.id == id }) {
                    result.parts[i].requirements.append(.init(project: project.name, quantity: count,
                        lineID: cmd.id, toBuy: count, incoming: 0, reserved: 0,
                        projectID: project.id, revision: 1, reference: cmd.reference))
                    if cmd.useStock == true { result.parts[i].useStock(only: [cmd.id]) }
                }
            case .editLine:
                for i in result.parts.indices {
                    guard let j = result.parts[i].requirements.firstIndex(where: { $0.lineID == cmd.lineID })
                    else { continue }
                    var line = result.parts[i].requirements[j]
                    if count == 0 {
                        result.parts[i].requirements.remove(at: j)
                    } else {
                        line.quantity = count
                        line.reference = cmd.reference
                        line.revision = (cmd.baseRevision ?? 0) + 1
                        // Installed pieces stay used up, even past what the line now needs.
                        let open = max(0, count - (line.installed ?? 0))
                        line.reserved = min(open, line.reserved ?? 0)
                        line.incoming = min(open - (line.reserved ?? 0), line.incoming ?? 0)
                        line.toBuy = open - (line.reserved ?? 0) - (line.incoming ?? 0)
                        result.parts[i].requirements[j] = line
                    }
                }
            case .renameProject:
                guard let i = result.projects?.firstIndex(where: { $0.id == cmd.projectID }),
                      let name = cmd.name, let old = result.projects?[i].name else { continue }
                result.projects?[i] = ProjectInfo(id: cmd.projectID!, name: name)
                for p in result.parts.indices {
                    for r in result.parts[p].requirements.indices where result.parts[p].requirements[r].projectID == cmd.projectID
                        || (result.parts[p].requirements[r].projectID == nil && result.parts[p].requirements[r].project == old) {
                        result.parts[p].requirements[r] = result.parts[p].requirements[r].renamed(name)
                    }
                }
                result.proposals = result.proposals?.map { $0.projectID == cmd.projectID ? $0.renamed(name) : $0 }
            case .deleteProject:
                guard let old = result.projects?.first(where: { $0.id == cmd.projectID }) else { continue }
                result.projects?.removeAll { $0.id == cmd.projectID }
                for p in result.parts.indices {
                    result.parts[p].requirements.removeAll { $0.projectID == cmd.projectID || $0.project == old.name }
                }
                result.proposals?.removeAll { $0.projectID == cmd.projectID }
            case .approve, .reject:
                result.proposals?.removeAll { $0.id == cmd.proposalID }
            case .saveShop:
                guard let id = cmd.shopID else { continue }
                let shop = Shop(id: id, name: cmd.name ?? "", address: cmd.address ?? "", latitude: cmd.latitude,
                                longitude: cmd.longitude, note: cmd.note ?? "")
                var shops = result.shops ?? []
                if let i = shops.firstIndex(where: { $0.id == id }) { shops[i] = shop } else { shops.append(shop) }
                result.shops = shops.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            case .deleteShop:
                result.shops?.removeAll { $0.id == cmd.shopID }
                result.stops?.removeAll { $0.shopID == cmd.shopID }
            case .planRun:
                result.stops = cmd.stops ?? []
            case .useStock:
                if let i = result.parts.firstIndex(where: { $0.id == cmd.partID }) {
                    // Earlier receipts are sent first. Don't reserve their pieces a second time.
                    let earlier = Set(edit.earlierPurchases)
                    let queued = pending.filter { $0.partID == cmd.partID && earlier.contains($0.id) }
                    let left = PartStatus(part: result.parts[i], queued: queued).lineRemaining
                    result.parts[i].useStock(only: cmd.lineIDs.map(Set.init), remaining: left)
                }
            case .borrow:
                for i in result.parts.indices {
                    result.parts[i].borrow(count, to: cmd.lineID, from: cmd.fromLineID)
                }
            case .install, .uninstall:
                for i in result.parts.indices {
                    result.parts[i].install(cmd.type == .install ? count : -count, line: cmd.lineID)
                }
            case .markStep:
                guard let project = cmd.projectID, let step = cmd.step,
                      let i = result.builds?.firstIndex(where: { $0.projectID == project }) else { continue }
                var progress = result.builds![i].progress[step] ?? .init()
                if let done = cmd.done { progress.done = done }
                if let note = cmd.note { progress.note = note.trimmingCharacters(in: .whitespacesAndNewlines) }
                result.builds![i].progress[step] = progress
            case .order:
                for i in result.parts.indices { result.parts[i].order(count, line: cmd.lineID, id: cmd.id) }
            case .receive:
                if let i = result.parts.firstIndex(where: { $0.id == cmd.partID }) {
                    result.parts[i].receive(count, order: cmd.orderID, line: cmd.lineID)
                    if cmd.stockOnly == true {
                        result.parts[i].lots = [Lot(id: cmd.id, quantity: count, free: count,
                                                    received: Date.now.formatted(.iso8601), review: false,
                                                    paid: cmd.paid, currency: cmd.currency)] + (result.parts[i].lots ?? [])
                    }
                }
            case .cancel:
                for i in result.parts.indices { result.parts[i].cancel(cmd.orderID) }
            case .addStock:
                guard let p = cmd.part else { continue }
                var part = Part(id: cmd.id.uuidString.lowercased(), new: p, purchased: count)
                part.lots = [Lot(id: cmd.id, quantity: count, free: count, received: Date.now.formatted(.iso8601), review: false,
                                 paid: cmd.paid, currency: cmd.currency)]
                result.parts.append(part)
            case .setPrice:
                if let i = result.parts.firstIndex(where: { $0.id == cmd.partID }) { result.parts[i].price = cmd.price }
            case .setPaid:
                for i in result.parts.indices {
                    guard let j = result.parts[i].lots?.firstIndex(where: { $0.id == cmd.receiptID }) else { continue }
                    result.parts[i].lots![j].paid = cmd.paid
                    result.parts[i].lots![j].currency = cmd.currency
                }
            case .tagPart:
                if let i = result.parts.firstIndex(where: { $0.id == cmd.partID }) {
                    result.parts[i].tag(add: cmd.add ?? [], remove: cmd.remove ?? [])
                }
            default: break
            }
        }
        return result
    }
}

extension Part {
    /// Mirrors the server: free lots, oldest first, go to the lines still to buy in list order.
    /// Lots held for review wait for an explicit allocation.
    mutating func useStock(only lineIDs: Set<UUID>? = nil, remaining: [Int]? = nil) {
        guard var lots, !lots.isEmpty else { return }
        let order = lots.indices.filter { !lots[$0].review && lots[$0].free > 0 }
            .sorted { (lots[$0].receivedAt ?? .distantPast, lots[$0].id.uuidString) < (lots[$1].receivedAt ?? .distantPast, lots[$1].id.uuidString) }
        for j in requirements.indices {
            if let lineIDs, !lineIDs.contains(requirements[j].lineID ?? UUID()) { continue }
            var short = remaining?[j] ?? requirements[j].toBuy ?? 0
            for i in order where short > 0 {
                let take = min(short, lots[i].free)
                lots[i].free -= take
                short -= take
                requirements[j].reserved = (requirements[j].reserved ?? 0) + take
                requirements[j].toBuy = (requirements[j].toBuy ?? 0) - take
            }
        }
        self.lots = lots
    }
}

extension Part {
    /// Mirrors the server: moves at most what the line needs and what the lender holds.
    mutating func borrow(_ quantity: Int, to target: UUID?, from source: UUID?) {
        guard target != source,
              let t = requirements.firstIndex(where: { $0.lineID != nil && $0.lineID == target }),
              let s = requirements.firstIndex(where: { $0.lineID != nil && $0.lineID == source }) else { return }
        let moved = min(quantity, requirements[t].toBuy ?? 0, requirements[s].reserved ?? 0)
        guard moved > 0 else { return }
        requirements[t].reserved = (requirements[t].reserved ?? 0) + moved
        requirements[t].toBuy = (requirements[t].toBuy ?? 0) - moved
        requirements[s].reserved = (requirements[s].reserved ?? 0) - moved
        requirements[s].toBuy = (requirements[s].toBuy ?? 0) + moved
    }
}

extension Part {
    /// Mirrors the server: reserved pieces are built in, or a negative count puts them back. At most what is there.
    mutating func install(_ quantity: Int, line: UUID?) {
        guard let j = requirements.firstIndex(where: { $0.lineID != nil && $0.lineID == line }) else { return }
        let reserved = requirements[j].reserved ?? 0, fitted = requirements[j].installed ?? 0
        let moved = min(reserved, max(-fitted, quantity))
        requirements[j].reserved = reserved - moved
        requirements[j].installed = fitted + moved
        installed = (installed ?? 0) + moved
    }
}

/// Reserved pieces of one line that can be marked as installed.
struct Fitting: Identifiable, Equatable {
    let part: Part
    let line: Part.Requirement
    let suggested: Int

    var id: String { line.id }
    var reserved: Int { line.reserved ?? 0 }

    /// Nil when nothing is on the shelf for the line, or the server can't record it.
    init?(_ part: Part, line: Part.Requirement?, suggested: Bool = true) {
        guard part.installed != nil, let line, line.lineID != nil, let reserved = line.reserved, reserved > 0
        else { return nil }
        self.part = part
        self.line = line
        self.suggested = suggested ? reserved : 0
    }

    func command(_ quantity: Int) -> LedgerCommand {
        LedgerCommand(type: .install, lineID: line.lineID, quantity: String(quantity))
    }
}

extension Project {
    /// Everything on the shelf for this project.
    var fittings: [Fitting] {
        parts.compactMap { status in Fitting(status.part, line: status.part.requirements.first { $0.project == name }) }
    }
}

extension Part {
    /// Mirrors the server: an order covers at most what the line still needs.
    mutating func order(_ quantity: Int, line: UUID?, id: UUID) {
        guard let j = requirements.firstIndex(where: { $0.lineID != nil && $0.lineID == line }) else { return }
        let take = min(quantity, requirements[j].toBuy ?? 0)
        guard take > 0 else { return }
        requirements[j].toBuy = (requirements[j].toBuy ?? 0) - take
        requirements[j].incoming = (requirements[j].incoming ?? 0) + take
        orders = (orders ?? []) + [OpenOrder(id: id, project: requirements[j].project, quantity: take, remaining: take)]
    }

    /// Mirrors the server for a receipt against an order or one line. Anything over the need stays free.
    mutating func receive(_ quantity: Int, order: UUID?, line: UUID?) {
        var target = line
        var fromOrder = 0
        if let order, let k = orders?.firstIndex(where: { $0.id == order }) {
            let o = orders![k]
            fromOrder = min(quantity, o.remaining)
            orders![k] = OpenOrder(id: o.id, project: o.project, quantity: o.quantity, remaining: o.remaining - fromOrder)
            if orders![k].remaining == 0 { orders!.remove(at: k) }
            target = requirements.first { $0.project == o.project && ($0.incoming ?? 0) > 0 }?.lineID
        }
        purchased += quantity
        guard let j = requirements.firstIndex(where: { $0.lineID != nil && $0.lineID == target }) else { return }
        let arrived = min(fromOrder, requirements[j].incoming ?? 0)
        requirements[j].incoming = (requirements[j].incoming ?? 0) - arrived
        requirements[j].reserved = (requirements[j].reserved ?? 0) + arrived
        let extra = min(quantity - arrived, requirements[j].toBuy ?? 0)
        requirements[j].toBuy = (requirements[j].toBuy ?? 0) - extra
        requirements[j].reserved = (requirements[j].reserved ?? 0) + extra
    }

    mutating func cancel(_ order: UUID?) {
        guard let k = orders?.firstIndex(where: { $0.id == order }) else { return }
        let o = orders!.remove(at: k)
        guard let j = requirements.firstIndex(where: { $0.project == o.project && ($0.incoming ?? 0) > 0 }) else { return }
        let back = min(o.remaining, requirements[j].incoming ?? 0)
        requirements[j].incoming = (requirements[j].incoming ?? 0) - back
        requirements[j].toBuy = (requirements[j].toBuy ?? 0) + back
    }
}

extension Part {
    init(id: String, new part: NewPart, purchased: Int) {
        self.init(id: id, name: part.name, code: part.code, spec: part.spec, requirements: [], purchased: purchased,
                  metadata: part.metadata, tags: (part.tags ?? []).map { PartTag(name: $0) }, price: part.price)
    }

    /// Mirrors the server: a tag that is already there keeps its spelling and its author.
    mutating func tag(add: [String], remove: [String]) {
        func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
        var kept = (tags ?? []).filter { tag in !remove.contains { same($0, tag.name) } }
        for name in add where !kept.contains(where: { same($0.name, name) }) { kept.append(PartTag(name: name)) }
        tags = kept
    }
}

extension Part.Requirement {
    func renamed(_ name: String) -> Self {
        .init(project: name, quantity: quantity, lineID: lineID, toBuy: toBuy, incoming: incoming,
              reserved: reserved, installed: installed, projectID: projectID, revision: revision, reference: reference, spent: spent)
    }
}

extension Proposal {
    func renamed(_ name: String) -> Self {
        .init(id: id, projectID: projectID, project: name, author: author, reference: reference, quantity: quantity,
              current: current, code: code, name: self.name, action: action, replaces: replaces, stale: stale,
              free: free, price: price)
    }
}

extension Project {
    var csv: String {
        func cell(_ value: String) -> String {
            let first = value.trimmingCharacters(in: .whitespacesAndNewlines).first
            let prefix = first.map { "=+-@".contains($0) } == true ? "'" : ""
            return "\"" + prefix + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var csv = "project,part_id,code,name,quantity,unit,reference,revision,category,manufacturer,material,dimensions,package,value,spec\r\n"
        for status in parts {
            let p = status.part
            let m = p.metadata
            for line in p.requirements where line.project == name {
                // One long literal of defaults takes the compiler too long to check.
                let details: [String?] = [line.reference, String(line.revision ?? 1), m?.category, m?.manufacturer,
                                          m?.material, m?.dimensions, m?.package, m?.value, p.spec]
                let row: [String] = [name, p.id, p.code, p.name, String(line.quantity), "each"] + details.map { $0 ?? "" }
                csv += row.map(cell).joined(separator: ",") + "\r\n"
            }
        }
        return csv
    }
}
