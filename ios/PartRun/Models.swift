import Foundation

struct Workspace: Codable, Equatable {
    var parts: [Part] = []
    var projects: [ProjectInfo]?
    /// Changes agents proposed. Older servers leave this out.
    var proposals: [Proposal]?
    /// Saved shops and the planned run, in order. Older servers leave these out.
    var shops: [Shop]?
    var stops: [RunStop]?
    /// Each project's print and build plan with the engineer's progress. Older servers leave this out.
    var builds: [Build]?
    /// What the server can do beyond the first release: "prices", "tags" and "recovery". Older servers leave this out.
    var features: [String]?
}

struct Part: Codable, Identifiable, Equatable {
    struct Requirement: Codable, Equatable, Identifiable {
        let project: String
        var quantity: Int
        var lineID: UUID?
        var toBuy: Int?
        var incoming: Int?
        var reserved: Int?
        /// Built in: used up, but still counted toward what the project needs. Older servers leave this out.
        var installed: Int?
        var projectID: UUID?
        var revision: Int?
        var reference: String?
        /// What was paid for the pieces this line holds. Nil when nobody said.
        var spent: [Spending]?

        /// Workspaces cached before lines had IDs hold one line per project.
        var id: String { lineID?.uuidString ?? project }
        /// Pieces the project already has, on the shelf or built in.
        var held: Int { (reserved ?? 0) + (installed ?? 0) }
    }

    let id: String
    let name: String
    let code: String
    let spec: String
    var requirements: [Requirement]
    /// Everything received, including pieces since installed.
    var purchased: Int
    /// Older servers leave this out, and don't accept installing.
    var installed: Int?
    var needsReview: Bool?
    var metadata: Specifications?
    var lots: [Lot]?
    var orders: [OpenOrder]?
    /// Older servers leave these out.
    var tags: [PartTag]?
    var price: PartPrice?

    // Older servers and cached workspaces only provided gross purchases.
    var outstanding: Int {
        let balances = requirements.compactMap(\.toBuy)
        return balances.count == requirements.count ? balances.reduce(0, +) : max(0, required - purchased)
    }
    var incoming: Int { requirements.compactMap(\.incoming).reduce(0, +) }
    var onHand: Int { max(0, purchased - (installed ?? 0)) }
    var lineIDs: [UUID]? {
        let ids = requirements.compactMap(\.lineID)
        return ids.isEmpty || ids.count != requirements.count ? nil : ids
    }

    var required: Int { requirements.reduce(0) { $0 + $1.quantity } }
}

/// A purchase waiting on this iPhone. Optional fields were added after the first prototype,
/// so queues saved by that build still decode.
struct Purchase: Codable, Identifiable, Equatable {
    static let quantities = 1...999

    var id = UUID()
    let partID: String
    let quantity: Int
    /// Set before the first send. The server may hold it from then on, so it can no longer be undone here.
    var attempted: Bool?
    var lineIDs: [UUID]?
    /// Names the purchase if its part has left the workspace.
    var code: String?
    /// The server refused it. It stays here, out of the way of later purchases, until the engineer decides.
    var rejected: Bool?
    /// What all of it cost, when the engineer said.
    var paid: String?
    var currency: String?
}

struct OfflineState: Codable, Equatable {
    var workspace = Workspace()
    var pending: [Purchase] = []
    var syncedAt: Date?
    var edits: [QueuedEdit]?
    /// The agent conversations, and messages waiting to be sent.
    var relay: RelayCache?
    /// The single nearby reminder. Never sent to the server.
    var reminder: NearbyReminder?
    var unsent: Int { pending.count + (edits?.count ?? 0) + (relay?.outbox.count ?? 0) }
    var refused: [Purchase] { pending.filter { $0.rejected == true } }

    /// Purchases go in the order they were recorded. `held` can still be undone, so it and everything after it wait.
    func nextPurchase(held: Purchase.ID?) -> Purchase? {
        guard edits?.first?.rejected != true, let next = pending.first(where: { $0.rejected != true }),
              next.id != held else { return nil }
        return next
    }

    /// Whether a sync would send anything now.
    func hasWork(held: Purchase.ID?) -> Bool { nextEdit != nil || nextPurchase(held: held) != nil }

    /// An edit waits for the purchases recorded before it.
    var nextEdit: QueuedEdit? {
        guard let edit = edits?.first, !edit.rejected,
              !pending.contains(where: { $0.rejected != true && edit.earlierPurchases.contains($0.id) })
        else { return nil }
        return edit
    }
}

/// A part as the engineer sees it, counting purchases the server has not received yet.
struct PartStatus: Identifiable, Equatable {
    let part: Part
    let queued: [Purchase]
    /// Set when Run shows one project: counts, progress and new purchases are about its line only.
    var project: String? = nil

    var id: String { part.id }
    var queuedQuantity: Int { queued.reduce(0) { $0 + $1.quantity } }
    var bought: Int { part.purchased + queuedQuantity }
    var onHand: Int { max(0, bought - (part.installed ?? 0)) }
    /// Bought beyond what projects need. Pieces used up in a deleted project, or past what a line needs, aren't extra.
    var extra: Int {
        let counted = part.requirements.reduce(0) { $0 + min($1.quantity, $1.installed ?? 0) }
        return max(0, bought - max(0, (part.installed ?? 0) - counted) - part.required)
    }
    var remaining: Int {
        guard let project, let left = lineRemaining else { return max(0, part.outstanding - queuedQuantity) }
        return zip(part.requirements, left).reduce(0) { $0 + ($1.0.project == project ? $1.1 : 0) }
    }
    /// Pieces this row is about: the project's line, or every project's.
    var needed: Int {
        guard let project else { return part.required }
        return part.requirements.reduce(0) { $0 + ($1.project == project ? $1.quantity : 0) }
    }
    var progress: Double { needed == 0 ? 1 : 1 - Double(remaining) / Double(needed) }
    /// Pieces of this row still on the printer: a printed part's open orders, up to what each line still needs.
    var printing: Int {
        guard part.isPrinted else { return 0 }
        return part.requirements.reduce(0) { total, line in
            guard project == nil || line.project == project else { return total }
            return total + min(line.incoming ?? 0, max(0, line.quantity - line.held))
        }
    }
    /// Printed pieces not made yet. A bought part on order is as good as bought; one on the printer isn't printed.
    var unprinted: Int { part.isPrinted ? remaining + printing : 0 }
    /// Each line's to-buy after the purchases queued here, applied the way the server will:
    /// in line order, within each purchase's lines. Nil for workspaces without line balances.
    var lineRemaining: [Int]? {
        let balances = part.requirements.compactMap(\.toBuy)
        guard balances.count == part.requirements.count else { return nil }
        var left = balances
        for purchase in queued {
            var quantity = purchase.quantity
            for i in left.indices where quantity > 0 {
                if let scope = purchase.lineIDs, let line = part.requirements[i].lineID, !scope.contains(line) { continue }
                let take = min(quantity, left[i])
                left[i] -= take
                quantity -= take
            }
        }
        return left
    }
    /// The lines a purchase recorded from this row may fill.
    var purchaseLineIDs: [UUID]? {
        guard let project else { return part.lineIDs }
        let ids = part.requirements.filter { $0.project == project }.compactMap(\.lineID)
        return ids.isEmpty ? part.lineIDs : ids
    }
    /// Don't silently broaden a filtered purchase if a refresh removes or replaces its lines.
    func stillApplies(to current: PartStatus) -> Bool {
        guard current.id == id else { return false }
        guard let project else { return true }
        let lines = current.part.requirements.filter { $0.project == project }
        guard !lines.isEmpty else { return false }
        if lines.count != current.part.requirements.count {
            guard current.lineRemaining != nil, lines.allSatisfy({ $0.lineID != nil }) else { return false }
        }
        return current.scoped(to: project).purchaseLineIDs == purchaseLineIDs
    }

    var canRecordAll: Bool { Purchase.quantities.contains(remaining) }

    var projects: String { part.requirements.map(\.project).formatted(.list(type: .and, width: .narrow)) }
    /// Stock nobody has reserved. Lots held for review wait for an explicit allocation.
    var freeStock: Int { (part.lots ?? []).reduce(0) { $0 + ($1.review ? 0 : $1.free) } }
    /// What Use Stock would take off this row.
    var usableStock: Int { min(freeStock, remaining) }

    /// What a Run row offers. Free stock first. With none left, a project's view can borrow
    /// what another project has reserved for this part.
    func stockOffer(project: String?) -> StockOffer? {
        guard let project else { return usableStock > 0 ? .use(usableStock, lineIDs: nil) : nil }
        guard let left = lineRemaining else { return nil }
        let mine = part.requirements.indices.filter { part.requirements[$0].project == project && left[$0] > 0 }
        guard let first = mine.first, let target = part.requirements[first].lineID else { return nil }
        if freeStock > 0 {
            let short = mine.reduce(0) { $0 + left[$1] }
            return .use(min(freeStock, short), lineIDs: mine.compactMap { part.requirements[$0].lineID })
        }
        // Borrow targets only one line.
        let short = left[first]
        let lenders = part.requirements.filter { $0.project != project && ($0.reserved ?? 0) > 0 && $0.lineID != nil }
        return lenders.isEmpty ? nil : .borrow(short, to: target, lenders: lenders)
    }

    func scoped(to project: String) -> PartStatus {
        var copy = self
        copy.project = project
        return copy
    }

    func matches(_ query: String) -> Bool {
        ([part.code, part.name, part.spec] + part.tagNames + part.requirements.map(\.project))
            .contains { $0.localizedStandardContains(query) }
    }
}

enum StockOffer: Equatable {
    /// Reserve this many from free stock, for these lines or all of the part's.
    case use(Int, lineIDs: [UUID]?)
    /// Take up to this many from one of the lenders' reservations, for the target line.
    case borrow(Int, to: UUID, lenders: [Part.Requirement])
}

struct Project: Identifiable, Equatable {
    let name: String
    let parts: [PartStatus]
    var projectID: UUID?

    /// Stable across a rename once the server has given the project an ID.
    var id: String { projectID?.uuidString ?? name }
    /// Parts still to buy. The aggregate shopping row can still be open after this project's line is covered.
    var open: Int { parts.count { !$0.part.isPrinted && $0.scoped(to: name).remaining > 0 } }
    /// Printed parts that aren't all printed yet.
    var unprinted: Int { parts.count { $0.scoped(to: name).unprinted > 0 } }
    /// The same work in pieces, which is what the engineer reads.
    var unprintedPieces: Int { parts.reduce(0) { $0 + $1.scoped(to: name).unprinted } }
    /// Parts to buy at all, covered or not.
    var bought: Int { parts.count { !$0.part.isPrinted } }
}

/// The shopping list for one project, or for all of them.
struct RunList: Equatable {
    let toBuy: [PartStatus]
    let covered: [PartStatus]
    /// Printed pieces in the same scope not made yet, counted like the project's Print page.
    /// They aren't shopping, but the project isn't done.
    let unprintedPieces: Int

    init(_ parts: [PartStatus], project: String?) {
        // A part no project needs any more, such as one from a deleted project, is stock, not shopping.
        // Printed parts are made on the project's Print page, not bought.
        let inScope = parts.filter { status in
            project.map { name in status.part.requirements.contains { $0.project == name } }
                ?? (!status.part.requirements.isEmpty || status.part.needsReview == true || !status.queued.isEmpty)
        }.map { status in project.map(status.scoped) ?? status }
        unprintedPieces = inScope.reduce(0) { $0 + $1.unprinted }
        let scoped = inScope.filter { !$0.part.isPrinted }
        toBuy = scoped.filter { $0.remaining > 0 }
        covered = scoped.filter { $0.remaining == 0 }
    }

    var isEmpty: Bool { toBuy.isEmpty && covered.isEmpty }
    var needed: Int { (toBuy + covered).reduce(0) { $0 + $1.needed } }
    /// Extra pieces of one part never hide a shortage of another.
    var bought: Int { needed - toBuy.reduce(0) { $0 + $1.remaining } }
}

struct StoredSession: Codable, Equatable {
    let endpoint: URL
    let accountID: String
    let token: String

    var cacheKey: String { endpoint.absoluteString + "|" + accountID }
}

enum PartRunError: Error {
    case rejected, invalidServer, invalidKey, unauthorized, server, storage, rateLimited
    /// The server refused the request and said why, as a stable code.
    case refused(String)
}
