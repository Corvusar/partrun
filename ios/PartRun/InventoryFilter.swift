import Foundation

/// What Inventory shows. It starts with what is on hand. `missing` widens that, and every other choice narrows it.
struct InventoryFilter: Equatable {
    enum Stock: Hashable { case onHand, free, onOrder }
    enum Kind: String, Hashable, CaseIterable { case all, notPrinted, printed, mechanical, electronic }

    /// A choice as it stands in the search field.
    enum Token: Hashable, Identifiable {
        case kind(Kind), tag(String)
        var id: Self { self }
    }

    var stock = Stock.onHand
    /// Also lists the parts nobody has yet. Off at first: Run and Projects already say what is missing.
    var missing = false
    var kind = Kind.all
    /// A part needs every one of these.
    var tags: [String] = []

    var narrowed: Bool { kind != .all || !tags.isEmpty }

    /// The search field's view of the same choices. It holds one kind, so the last one picked counts.
    var tokens: [Token] {
        get { (kind == .all ? [] : [.kind(kind)]) + tags.map(Token.tag) }
        set {
            kind = .all
            tags = []
            for token in newValue {
                switch token {
                case .kind(let picked): kind = picked
                case .tag(let name): if !tags.contains(name) { tags.append(name) }
                }
            }
        }
    }

    func matches(_ status: PartStatus, query: String = "") -> Bool {
        let part = status.part
        switch stock {
        case .onHand: guard missing || status.onHand > 0 else { return false }
        case .free: guard part.freePieces > 0 else { return false }
        case .onOrder: guard part.incoming > 0 else { return false }
        }
        switch kind {
        case .all: break
        case .notPrinted: guard !part.isPrinted else { return false }
        case .printed: guard part.isPrinted else { return false }
        case .mechanical, .electronic: guard part.metadata?.category == kind.rawValue else { return false }
        }
        return tags.allSatisfy { tag in part.tagNames.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }
            && (query.isEmpty || status.matches(query))
    }
}

extension Part {
    var tagNames: [String] { (tags ?? []).map(\.name) }
    /// Pieces no project has reserved, with any held for review.
    var freePieces: Int { (lots ?? []).reduce(0) { $0 + $1.free } }
}
