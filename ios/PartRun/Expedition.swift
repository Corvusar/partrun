import Foundation

/// A shop the engineer buys from. Coordinates are optional: an address alone still navigates.
struct Shop: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    var name: String
    var address: String
    var latitude: Double?
    var longitude: Double?
    var note: String

    var hasLocation: Bool { latitude != nil && longitude != nil }

    /// What a map app searches for when there are no coordinates.
    var destination: String {
        if let latitude, let longitude { return "\(latitude),\(longitude)" }
        return [name, address].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Google Maps opens its app when installed, and the web otherwise.
    var googleMapsURL: URL {
        URL(string: "https://www.google.com/maps/dir/?api=1&destination=" + Self.encoded(destination))!
    }

    /// Used when there are no coordinates to hand to MapKit.
    var appleMapsURL: URL {
        URL(string: "https://maps.apple.com/?daddr=" + Self.encoded(destination))!
    }

    /// `URLComponents` leaves `&`, `+` and `=` alone in a query value, which would split a name like “A & B”.
    static func encoded(_ value: String) -> String {
        // Unreserved ASCII only. `alphanumerics` would also pass letters such as İ and ş through unencoded.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

/// One stop of the run: a shop, the parts to get there, and whether the engineer has been.
struct RunStop: Codable, Equatable, Hashable {
    let shopID: UUID
    var partIDs: [String]
    var visited: Bool

    init(shopID: UUID, partIDs: [String] = [], visited: Bool = false) {
        self.shopID = shopID
        self.partIDs = partIDs
        self.visited = visited
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        shopID = try container.decode(UUID.self, forKey: .shopID)
        partIDs = try container.decodeIfPresent([String].self, forKey: .partIDs) ?? []
        visited = try container.decodeIfPresent(Bool.self, forKey: .visited) ?? false
    }
}

/// The run as the engineer walks it, from the cached workspace.
struct Itinerary: Equatable {
    struct Leg: Identifiable, Equatable {
        let number: Int
        let shop: Shop
        let stop: RunStop
        /// Still to buy here, and already covered.
        let toBuy: [PartStatus]
        let covered: [PartStatus]

        var id: UUID { shop.id }
    }

    let legs: [Leg]
    /// Parts still to buy that no stop has.
    let unassigned: [PartStatus]

    init(shops: [Shop], stops: [RunStop], parts: [PartStatus]) {
        let byID = Dictionary(parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let known = Dictionary(shops.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var number = 0
        legs = stops.compactMap { stop in
            guard let shop = known[stop.shopID] else { return nil }
            number += 1
            let here = stop.partIDs.compactMap { byID[$0] }
            return Leg(number: number, shop: shop, stop: stop, toBuy: here.filter { $0.remaining > 0 },
                       covered: here.filter { $0.remaining == 0 })
        }
        let assigned = Set(stops.flatMap(\.partIDs))
        unassigned = parts.filter { $0.remaining > 0 && !$0.part.isPrinted && !assigned.contains($0.id) }
    }

    /// The first stop not marked visited.
    var next: Leg? { legs.first { !$0.stop.visited } }

    func leg(_ shop: UUID) -> Leg? { legs.first { $0.shop.id == shop } }

    /// The stop a part is bought at, if any.
    func stop(of part: Part.ID) -> Leg? { legs.first { $0.stop.partIDs.contains(part) } }

    // Changes, each returning the whole run to send as one command.

    static func moving(_ stops: [RunStop], from source: IndexSet, to destination: Int) -> [RunStop] {
        var result = stops
        let moved = source.sorted().map { result[$0] }
        for index in source.sorted(by: >) { result.remove(at: index) }
        let offset = source.filter { $0 < destination }.count
        result.insert(contentsOf: moved, at: destination - offset)
        return result
    }

    /// Gives a stop exactly these parts. A part taken from another stop leaves it.
    static func assigning(_ parts: Set<String>, to shop: UUID, in stops: [RunStop]) -> [RunStop] {
        stops.map { stop in
            var stop = stop
            if stop.shopID == shop {
                let kept = stop.partIDs.filter(parts.contains)
                stop.partIDs = kept + parts.subtracting(kept).sorted()
            } else {
                stop.partIDs.removeAll(where: parts.contains)
            }
            return stop
        }
    }
}

/// The one nearby reminder. It lives on this iPhone only; iOS watches the place, PartRun never reads where you are.
struct NearbyReminder: Codable, Equatable {
    enum Reach: String, Codable, CaseIterable { case shop, district }

    var shopID: UUID
    var reach: Reach
    /// When iOS was last asked to watch, and when it last reminded. A reminder waits out the cooldown.
    var armedAt: Date?
    var firedAt: Date?

    static let cooldown: TimeInterval = 6 * 3600

    var radius: Double { reach == .shop ? 150 : 1000 }

    /// Whether iOS should be watching now: a located shop, something to buy there, and no recent reminder.
    func shouldArm(shop: Shop?, outstanding: Int, now: Date) -> Bool {
        guard let shop, shop.hasLocation, outstanding > 0 else { return false }
        if let firedAt, now.timeIntervalSince(firedAt) < Self.cooldown { return false }
        return true
    }
}

extension Itinerary {
    /// What a reminder for this shop is about: its stop's parts, or everything still to buy when no stop has it.
    func outstanding(at shop: UUID, parts: [PartStatus]) -> Int {
        if let leg = leg(shop), !leg.stop.partIDs.isEmpty { return leg.toBuy.count }
        return parts.count { $0.remaining > 0 && !$0.part.isPrinted }
    }
}
