import Foundation

struct API {
    struct Login: Codable {
        let accountID: String
        let token: String
        let recoveryKey: String?
    }

    private struct Health: Decodable {
        let status: String
        let api: Int
        /// Older servers leave this out.
        let source: String?
    }

    /// The server rejects unknown fields, so local queue state stays out of the request.
    private struct Receipt: Encodable {
        let id: UUID
        let partID: String
        let quantity: Int
        let lineIDs: [UUID]?
        let paid: String?
        let currency: String?
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let http = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    static let hosted: String = {
        #if targetEnvironment(simulator)
        // UI tests run against a disposable local server.
        if let server = ProcessInfo.processInfo.environment["PARTRUN_SERVER"] { return server }
        #endif
        return "https://partrun.corvusar.com"
    }()
    let endpoint: URL

    init(_ input: String) throws {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: input),
              Self.allowed(scheme: components.scheme, host: components.host),
              components.host?.isEmpty == false, components.user == nil,
              components.password == nil, components.query == nil, components.fragment == nil else {
            throw PartRunError.invalidServer
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        // Accept a server mounted under a reverse proxy prefix.
        components.path = components.path.isEmpty ? "" : "/" + components.path.split(separator: "/").joined(separator: "/")
        guard let url = components.url else { throw PartRunError.invalidServer }
        endpoint = url
    }

    private static func allowed(scheme: String?, host: String?) -> Bool {
        #if targetEnvironment(simulator)
        if scheme == "http", host == "localhost" { return true }
        #endif
        return scheme?.lowercased() == "https"
    }

    func checkServer() async throws {
        let result: Health = try await decode("health")
        guard result.api == 1, result.status == "ok" else { throw PartRunError.invalidServer }
    }

    /// Where this server's source is. A changed server has to offer its own.
    func source() async throws -> URL? {
        let result: Health = try await decode("health")
        guard let source = result.source.flatMap(URL.init(string:)), source.scheme == "https" else { return nil }
        return source
    }

    /// The server allows a few new accounts a day per device, and keeps only a hash of `device` for that day.
    func create(device: UUID) async throws -> Login {
        let body = try await send("v1/accounts", method: "POST", token: nil, device: device)
        return try JSONDecoder().decode(Login.self, from: body)
    }

    func recover(_ key: String) async throws -> Login {
        let data = try JSONEncoder().encode(["key": key])
        do {
            return try await decode("v1/sessions", method: "POST", data: data)
        } catch PartRunError.unauthorized {
            throw PartRunError.invalidKey
        }
    }

    /// The current key again, so an unlocked phone alone can't replace it. The new key waits until it's confirmed.
    func startKeyChange(current key: String, token: String) async throws -> String {
        struct Started: Decodable { let recoveryKey: String }
        let body = try await send("v1/recovery", method: "POST", token: token, data: JSONEncoder().encode(["key": key]), detailed: true)
        return try JSONDecoder().decode(Started.self, from: body).recoveryKey
    }

    struct KeyChange: Decodable {
        let token: String
        /// The computers that lost access, by name.
        let computers: [String]
    }

    /// Ends every session and computer, this session included. The answer holds this phone's new one.
    func confirmKeyChange(_ key: String, token: String) async throws -> KeyChange {
        let body = try await send("v1/recovery/confirm", method: "POST", token: token, data: JSONEncoder().encode(["key": key]), detailed: true)
        return try JSONDecoder().decode(KeyChange.self, from: body)
    }

    func workspace(token: String) async throws -> Workspace {
        try await decode("v1/workspace", token: token)
    }

    func purchase(_ purchase: Purchase, token: String) async throws -> Workspace {
        try await decode("v1/purchases", method: "POST", token: token, data: JSONEncoder().encode(
            Receipt(id: purchase.id, partID: purchase.partID, quantity: purchase.quantity, lineIDs: purchase.lineIDs,
                    paid: purchase.paid, currency: purchase.currency)
        ))
    }

    func submit(_ command: LedgerCommand, token: String) async throws {
        _ = try await send("v1/commands", method: "POST", token: token, data: JSONEncoder().encode(command))
    }

    /// A project's 3D model. URLSession unpacks the gzip.
    /// `quietly` is for a download nobody is waiting for. It leaves Low Data Mode alone.
    func model(project: UUID, token: String, quietly: Bool = false) async throws -> Data {
        try await send("v1/projects/\(project.uuidString.lowercased())/model", method: "GET", token: token, detailed: true,
                       timeout: 120, quietly: quietly)
    }

    func storage(token: String) async throws -> ServerStorage {
        try await decode("v1/storage", token: token)
    }

    /// Says that this iPhone has saved a model, or deleted it.
    func keep(model sha: String, project: UUID, _ kept: Bool, token: String) async throws {
        struct Kept: Encodable { let sha256: String; let kept: Bool }
        _ = try await send("v1/projects/\(project.uuidString.lowercased())/model/kept", method: "PUT", token: token,
                           data: JSONEncoder().encode(Kept(sha256: sha, kept: kept)))
    }

    /// Deletes the server's copy of one project's model, or of all of them.
    func dropModels(project: UUID?, token: String) async throws {
        let path = project.map { "v1/projects/\($0.uuidString.lowercased())/model" } ?? "v1/storage/models"
        _ = try await send(path, method: "DELETE", token: token)
    }

    // The workstation relay

    struct ConnectCode: Decodable, Equatable {
        let code: String
        let expires: String
    }

    private struct MessageBody: Encodable {
        let id: UUID
        let projectID: UUID
        let text: String
        let photo: String?
        let bindingID: UUID?
    }

    struct Answer: Encodable {
        var decision: String?
        var answers: [String: [String]]?
    }

    func workstations(token: String) async throws -> [Workstation] {
        try await decode("v1/hosts", token: token)
    }

    func computers(token: String) async throws -> [Computer] {
        try await decode("v1/computers", token: token)
    }

    /// Connects one computer, once. The code can't turn on messages.
    func connectCode(token: String) async throws -> ConnectCode {
        try await decode("v1/computers/code", method: "POST", token: token)
    }

    func setMessages(_ on: Bool, computer: UUID, token: String) async throws {
        _ = try await send("v1/computers/\(computer.uuidString.lowercased())", method: "PATCH", token: token,
                           data: JSONEncoder().encode(["messages": on]))
    }

    func disconnect(computer: UUID, token: String) async throws {
        _ = try await send("v1/computers/\(computer.uuidString.lowercased())", method: "DELETE", token: token)
    }

    func unbind(_ binding: UUID, token: String) async throws {
        _ = try await send("v1/bindings/\(binding.uuidString.lowercased())", method: "DELETE", token: token)
    }

    func relay(after cursor: Int, token: String) async throws -> RelayFeed {
        try await decode("v1/relay", query: [URLQueryItem(name: "after", value: String(cursor)),
                                             URLQueryItem(name: "limit", value: "200")], token: token)
    }

    /// Repeating a send is harmless: the server keeps one message per ID.
    func send(_ message: QueuedMessage, photo: Data?, token: String) async throws {
        let body = MessageBody(id: message.id, projectID: message.projectID, text: message.text,
                               photo: photo?.base64EncodedString(), bindingID: message.bindingID)
        _ = try await send("v1/messages", method: "POST", token: token, data: JSONEncoder().encode(body), detailed: true)
    }

    func cancel(message: UUID, token: String) async throws {
        _ = try await send("v1/messages/\(message.uuidString.lowercased())/cancel", method: "POST", token: token, detailed: true)
    }

    func resend(message: UUID, token: String) async throws {
        _ = try await send("v1/messages/\(message.uuidString.lowercased())/resend", method: "POST", token: token, detailed: true)
    }

    func answer(_ request: UUID, with answer: Answer, token: String) async throws {
        _ = try await send("v1/requests/\(request.uuidString.lowercased())", method: "POST", token: token,
                           data: JSONEncoder().encode(answer), detailed: true)
    }

    func revoke(token: String) async throws {
        _ = try await send("v1/session", method: "DELETE", token: token)
    }

    private func decode<T: Decodable>(
        _ path: String, method: String = "GET", query: [URLQueryItem] = [], token: String? = nil, data: Data? = nil
    ) async throws -> T {
        try JSONDecoder().decode(T.self, from: await send(path, method: method, query: query, token: token, data: data))
    }

    /// `detailed` turns a refusal into `.refused(code)`, for callers that act on the reason.
    private func send(
        _ path: String, method: String, query: [URLQueryItem] = [], token: String?, data: Data? = nil,
        detailed: Bool = false, timeout: TimeInterval? = nil, quietly: Bool = false, device: UUID? = nil
    ) async throws -> Data {
        var url = endpoint.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: timeout ?? data.map { $0.count > 100_000 ? 60 : 12 } ?? 12)
        request.httpMethod = method
        request.allowsConstrainedNetworkAccess = !quietly
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ios", forHTTPHeaderField: "X-PartRun-Client")
        if let device { request.setValue(device.uuidString.lowercased(), forHTTPHeaderField: "X-PartRun-Device") }
        if data != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let body: Data
        let response: URLResponse
        do {
            (body, response) = try await Self.http.data(for: request)
        } catch let error as URLError where error.code == .networkConnectionLost &&
                    (path == "v1/commands" || path == "v1/purchases" || path == "v1/messages") {
            // A stale keep-alive can close after URLSession has written the POST.
            // Only these routes deduplicate by the UUID in the unchanged body.
            try await Task.sleep(for: .milliseconds(500))
            (body, response) = try await Self.http.data(for: request)
        }
        guard let response = response as? HTTPURLResponse else { throw PartRunError.server }
        switch response.statusCode {
        case 200..<300: return body
        case 401: throw PartRunError.unauthorized
        case 404, 409, 422:
            if detailed { throw PartRunError.refused(Self.code(body) ?? "rejected") }
            throw PartRunError.rejected
        case 403 where Self.code(body) == "signup_closed": throw PartRunError.refused("signup_closed")
        case 429 where Self.code(body) == "too_many_accounts": throw PartRunError.refused("too_many_accounts")
        case 429 where Self.code(body) == "signups_full": throw PartRunError.refused("signups_full")
        case 429: throw PartRunError.rateLimited
        default: throw PartRunError.server
        }
    }

    /// The server sends `{"detail": "code"}` or `{"detail": {"code": "code"}}`.
    private static func code(_ body: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        if let detail = object["detail"] as? String { return detail }
        return (object["detail"] as? [String: Any])?["code"] as? String
    }
}
