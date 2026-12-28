import Foundation

/// A connected computer: the access its CLI and agents share, and whether it may take messages.
struct Computer: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let seen: String?
    let expires: String?
    /// False once its access has run out, and for a workstation paired only for messages.
    let access: Bool
    let messages: Bool
    let hostID: UUID?
    /// Its relay is running.
    let online: Bool

    /// Set up with `partrun bridge pair`. It has nothing but messages, so there is nothing to switch.
    var messagesOnly: Bool { hostID == id }
}

/// A computer with messages on, and the threads it relays for.
struct Workstation: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let online: Bool
    let seen: String?
    let bindings: [ThreadBinding]
}

/// One project's agent thread on one workstation.
struct ThreadBinding: Codable, Identifiable, Equatable {
    let id: UUID
    let projectID: UUID
    let project: String
    let agent: String
    let label: String
}

struct AskOption: Codable, Equatable, Hashable {
    let label: String
    let description: String
}

struct AskQuestion: Codable, Equatable, Identifiable {
    let id: String
    let header: String
    let question: String
    let options: [AskOption]
    let other: Bool
}

/// The server's transcript entries. Only the fields of each kind are set.
struct RelayEvent: Codable, Equatable, Identifiable {
    struct Body: Codable, Equatable {
        var text: String?
        var photo: Bool?
        var state: String?
        var reason: String?
        var attempt: Int?
        var item: String?
        var status: String?
        var files: FileCount?
        var requestID: UUID?
        var type: String?
        var expires: String?
        var questions: [AskQuestion]?
        var command: String?
        var folder: String?
        var decision: String?
        var answers: [String: [String]]?
    }

    /// Activity reports a count of changed files, a file change request lists their names.
    enum FileCount: Codable, Equatable {
        case count(Int), names([String])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let count = try? container.decode(Int.self) { self = .count(count) }
            else { self = .names(try container.decode([String].self)) }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .count(let count): try container.encode(count)
            case .names(let names): try container.encode(names)
            }
        }
    }

    let seq: Int
    let projectID: UUID
    let bindingID: UUID
    let messageID: UUID?
    let kind: String
    let body: Body
    let at: String

    var id: Int { seq }
}

struct RelayFeed: Codable {
    let cursor: Int
    let events: [RelayEvent]
}

/// A message written on this iPhone and not yet accepted by the server.
struct QueuedMessage: Codable, Identifiable, Equatable {
    var id = UUID()
    let projectID: UUID
    /// The thread the engineer saw when writing. The server refuses the message if it changed.
    var bindingID: UUID?
    let text: String
    /// A JPEG in the app's photo folder.
    var photo: String?
    var created = Date.now
    /// Why the server refused it: the project's thread changed, or it has none.
    var refused: String?
}

/// A proposed BOM change, waiting for the engineer.
struct Proposal: Codable, Identifiable, Equatable {
    let id: UUID
    let projectID: UUID
    let project: String
    let author: String?
    let reference: String?
    let quantity: Int
    let current: Int
    let code: String
    let name: String
    let action: String
    let replaces: String?
    let stale: Bool
    /// Free stock of the proposed part, which approval reserves first. Older servers leave it out.
    var free: Int? = nil
    /// The proposed part's estimate, when it has one.
    var price: PartPrice? = nil

    /// How much of the change free stock covers.
    var fromStock: Int {
        let added = action == "change" ? max(0, quantity - current) : action == "remove" ? 0 : quantity
        return min(free ?? 0, added)
    }
}

/// What the Agent tab keeps between launches.
struct RelayCache: Codable, Equatable {
    var hosts: [Workstation] = []
    /// As last read by the Computers page.
    var computers: [Computer]?
    var cursor = 0
    var events: [RelayEvent] = []
    var outbox: [QueuedMessage] = []
    /// Photos sent from this iPhone, by message, for the transcript.
    var photos: [UUID: String] = [:]

    static let kept = 1000

    mutating func append(_ feed: RelayFeed) {
        let known = Set(events.map(\.seq))
        events += feed.events.filter { !known.contains($0.seq) }
        if events.count > Self.kept { events.removeFirst(events.count - Self.kept) }
        cursor = max(cursor, feed.cursor)
    }

    func binding(for project: UUID) -> (ThreadBinding, Workstation)? {
        for host in hosts {
            if let binding = host.bindings.first(where: { $0.projectID == project }) { return (binding, host) }
        }
        return nil
    }
}

/// Where a message is, in the words the engineer sees. Delivery and the agent's progress stay apart.
enum Delivery: String, Equatable {
    case onPhone, needsReview, waitingForWorkstation, waitingForTurn, delivered, sending, working, checking
    case answered, failed, interrupted, cancelled

    init(server state: String, online: Bool) {
        switch state {
        case "queued": self = online ? .delivered : .waitingForWorkstation
        case "delivered": self = .delivered
        case "waiting": self = .waitingForTurn
        case "sending": self = .sending
        case "running": self = .working
        case "uncertain": self = .checking
        case "completed": self = .answered
        case "failed": self = .failed
        case "interrupted": self = .interrupted
        default: self = .cancelled
        }
    }

    var cancellable: Bool { [.waitingForWorkstation, .waitingForTurn, .delivered, .checking].contains(self) }
    var finished: Bool { [.answered, .failed, .interrupted, .cancelled].contains(self) }
}

/// A question or approval from the agent, and where it stands.
struct AgentRequest: Identifiable, Equatable {
    enum State: Equatable { case open, answered, applied, expired }

    let id: UUID
    let type: String
    let questions: [AskQuestion]
    let command: String?
    let folder: String?
    let files: [String]
    let reason: String?
    let expires: Date?
    var state: State
    var decision: String?
    var answers: [String: [String]]?

    var isApproval: Bool { type != "question" }

    func current(at now: Date) -> State {
        if state == .open, let expires, expires <= now { return .expired }
        return state
    }
}

struct Exchange: Identifiable, Equatable {
    enum Reply: Equatable, Identifiable {
        case agent(Int, String)
        case activity(Int, item: String, status: String, files: Int?)
        case request(AgentRequest)

        var id: String {
            switch self {
            case .agent(let seq, _): "a\(seq)"
            case .activity(let seq, _, _, _): "w\(seq)"
            case .request(let request): request.id.uuidString
            }
        }
    }

    let id: UUID
    let text: String
    let photo: String?
    let delivery: Delivery
    let reason: String?
    let replies: [Reply]
    let queued: QueuedMessage?

    var openRequests: Int {
        replies.count { reply in
            guard case .request(let request) = reply else { return false }
            return request.current(at: .now) == .open
        }
    }
}

/// Only the latest selection may finish, including after an explicit cancellation.
struct AttachmentLoad {
    private(set) var current: UUID?

    mutating func begin() -> UUID {
        let id = UUID()
        current = id
        return id
    }

    mutating func cancel() { current = nil }

    mutating func finish(_ id: UUID) -> Bool {
        guard current == id else { return false }
        current = nil
        return true
    }
}

/// The relay validates the entire message in Unicode code points, including the part prefix.
struct AgentDraft {
    static let messageLimit = 4000
    let message: String
    let count: Int
    let limit: Int

    init(_ input: String, about part: Part? = nil, in project: String = "") {
        let draft = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = Conversation.text("", about: part, in: project)
        message = prefix + draft
        count = draft.unicodeScalars.count
        limit = max(0, Self.messageLimit - prefix.unicodeScalars.count)
    }

    func canSend(loading: Bool) -> Bool {
        !loading && count > 0 && count <= limit
    }
}

enum Conversation {
    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(value, strategy: .iso8601))
    }

    /// Exchanges for every project the relay mentions.
    static func all(_ cache: RelayCache, online: Bool) -> [UUID: [Exchange]] {
        let projects = Set(cache.events.map(\.projectID)).union(cache.outbox.map(\.projectID))
        return projects.reduce(into: [:]) { $0[$1] = build(cache, project: $1, online: online) }
    }

    /// One project's exchanges, oldest first: what the server has, then what waits on this iPhone.
    static func build(_ cache: RelayCache, project: UUID, online: Bool) -> [Exchange] {
        var order: [UUID] = []
        var texts: [UUID: (String, Bool)] = [:]
        var states: [UUID: (String, String?)] = [:]
        var replies: [UUID: [Exchange.Reply]] = [:]
        var requests: [UUID: (UUID, Int)] = [:]
        for event in cache.events where event.projectID == project {
            guard let message = event.messageID else { continue }
            let body = event.body
            switch event.kind {
            case "message":
                if texts[message] == nil { order.append(message) }
                texts[message] = (body.text ?? "", body.photo == true)
                states[message] = ("queued", nil)
            case "status":
                states[message] = (body.state ?? "queued", body.reason)
            case "agent":
                replies[message, default: []].append(.agent(event.seq, body.text ?? ""))
            case "activity":
                // A start is noise once the outcome arrives. Show only how each piece of work went.
                guard body.status != "started" else { continue }
                var count: Int?
                if case .count(let n) = body.files { count = n }
                replies[message, default: []].append(.activity(event.seq, item: body.item ?? "", status: body.status ?? "",
                                                               files: count))
            case "request":
                guard let id = body.requestID else { continue }
                var names: [String] = []
                if case .names(let files) = body.files { names = files }
                let request = AgentRequest(id: id, type: body.type ?? "question", questions: body.questions ?? [],
                                           command: body.command, folder: body.folder, files: names, reason: body.reason,
                                           expires: date(body.expires), state: .open)
                requests[id] = (message, replies[message, default: []].count)
                replies[message, default: []].append(.request(request))
            case "resolution":
                guard let id = body.requestID, case let (owner, index)? = requests[id],
                      case .request(var request) = replies[owner]?[index] else { continue }
                switch body.state {
                case "answered":
                    request.state = .answered
                    request.decision = body.decision
                    request.answers = body.answers
                case "applied": request.state = .applied
                default: if request.state == .open || request.state == .answered { request.state = .expired }
                }
                replies[owner]?[index] = .request(request)
            default: continue
            }
        }
        let host = cache.binding(for: project)?.1
        var result = order.compactMap { id -> Exchange? in
            guard case let (text, photo)? = texts[id] else { return nil }
            let (state, reason) = states[id] ?? ("queued", nil)
            return Exchange(id: id, text: text, photo: photo ? cache.photos[id] ?? "" : nil,
                            delivery: Delivery(server: state, online: host?.online ?? online),
                            reason: reason, replies: replies[id] ?? [], queued: nil)
        }
        let sent = Set(order)
        for queued in cache.outbox where queued.projectID == project && !sent.contains(queued.id) {
            result.append(Exchange(id: queued.id, text: queued.text, photo: queued.photo,
                                   delivery: queued.refused == nil ? .onPhone : .needsReview,
                                   reason: queued.refused, replies: [], queued: queued))
        }
        return result
    }

    /// The text the agent receives when a question starts from a part.
    static func text(_ draft: String, about part: Part?, in project: String) -> String {
        guard let part else { return draft }
        let spec = [part.name, part.spec].filter { !$0.isEmpty }.joined(separator: ", ")
        return "About \(part.code) (\(spec)) in \(project):\n\(draft)"
    }
}
