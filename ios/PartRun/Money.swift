import Foundation

/// An estimate for one piece, with where it came from. Amounts travel as text, so no float rounds them.
struct PartPrice: Codable, Equatable {
    let amount: String
    let currency: String
    var url: String?
    /// Set by the server: when the price was given, and by which agent. No agent means the engineer.
    var at: String?
    var by: String?

    var value: Decimal? { Money.decimal(amount) }
    var date: Date? { at.flatMap(Money.date) }
    /// The server takes only HTTPS pages. Checked here too, because it opens in a browser.
    var link: URL? { url.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.host() != nil ? $0 : nil } }

    /// Old enough that the shop has probably changed it.
    func stale(now: Date = .now) -> Bool { date.map { now.timeIntervalSince($0) > 30 * 86_400 } ?? false }
}

struct PartTag: Codable, Equatable {
    let name: String
    var by: String?
}

/// What was paid for the pieces a line holds, in one currency.
struct Spending: Codable, Equatable {
    let currency: String
    let amount: String
    let pieces: Int
}

enum Money {
    static let showKey = "showPrices"
    static let currencyKey = "currency"
    static let localCurrency = Locale.current.currency?.identifier ?? "EUR"

    static func decimal(_ text: String) -> Decimal? { Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) }

    static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }

    /// What someone typed, as the server wants it: digits, a point, at most four decimals. Nil when it isn't an amount.
    /// Comma and point both work, because a Turkish keyboard has the one and a shop's page the other.
    static func plain(_ typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ $0.allSatisfy { "0"..."9" ~= $0 } }),
              parts[0].count <= 12, parts.count == 1 || parts[1].count <= 4, text.contains(where: \.isNumber) else { return nil }
        let whole = parts[0].drop { $0 == "0" }
        return (whole.isEmpty ? "0" : String(whole)) + (parts.count == 2 && !parts[1].isEmpty ? "." + parts[1] : "")
    }

    static func format(_ amount: Decimal, _ currency: String, locale: Locale = .current) -> String {
        amount.formatted(.currency(code: currency).locale(locale))
    }

    static func format(_ amounts: [String: Decimal], locale: Locale = .current) -> String {
        amounts.sorted { $0.key < $1.key }.map { format($0.value, $0.key, locale: locale) }.joined(separator: " + ")
    }
}

/// What a project cost so far, and what the rest should cost. Currencies are never added together.
struct ProjectCost: Equatable {
    struct Line: Equatable, Identifiable {
        let status: PartStatus
        /// Pieces without a payment: still to get, or got without saying what they cost.
        let rest: Int
        let paid: [String: Decimal]
        let estimated: [String: Decimal]
        var id: String { status.id }
        var priced: Bool { rest == 0 || !estimated.isEmpty }
    }

    let lines: [Line]
    private(set) var paid: [String: Decimal] = [:]
    private(set) var estimated: [String: Decimal] = [:]
    var total: [String: Decimal] { paid.merging(estimated, uniquingKeysWith: +) }
    /// A printed part costs filament, which few people price. It counts only once it has a price.
    var unpriced: [Line] { lines.filter { !$0.priced && !$0.status.part.isPrinted } }
    var counted: Int { lines.count { $0.priced } + unpriced.count }
    var priced: Int { counted - unpriced.count }

    init(_ project: Project) {
        lines = project.parts.compactMap { status in
            guard let line = status.part.requirements.first(where: { $0.project == project.name }) else { return nil }
            let spent = line.spent ?? []
            let rest = max(0, line.quantity - spent.reduce(0) { $0 + $1.pieces })
            var estimate: [String: Decimal] = [:]
            if rest > 0, let price = status.part.price, let value = price.value { estimate[price.currency] = value * Decimal(rest) }
            return Line(status: status, rest: rest,
                        paid: Dictionary(spent.compactMap { entry in Money.decimal(entry.amount).map { (entry.currency, $0) } },
                                         uniquingKeysWith: +),
                        estimated: estimate)
        }
        for line in lines {
            paid.merge(line.paid, uniquingKeysWith: +)
            estimated.merge(line.estimated, uniquingKeysWith: +)
        }
    }
}
