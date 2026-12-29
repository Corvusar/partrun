import Foundation
import ImageIO
import UIKit

/// Photos written on this iPhone for the agent. Re-encoding drops the camera's metadata, location included.
enum PhotoStore {
    static let longestSide: CGFloat = 1600
    static let limit = 1_900_000

    static var directory: URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else { return nil }
        let folder = base.appending(path: "PartRun/Photos")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder
    }

    /// A library photo no larger than PartRun sends. The original is never decoded at full size.
    nonisolated static func fitted(_ data: Data) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return downsample(source, pixels: longestSide)
    }

    /// A camera picture, upright and no larger than PartRun sends. Drawn away from the main thread.
    nonisolated static func fitted(_ image: UIImage) async -> UIImage { resized(image) }

    static func downsample(_ source: CGImageSource, pixels: CGFloat) -> UIImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary).map { UIImage(cgImage: $0) }
    }

    private static func resized(_ image: UIImage) -> UIImage {
        let scale = min(1, longestSide / max(image.size.width, image.size.height, 1))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func jpeg(_ image: UIImage) -> Data? {
        let ready: UIImage
        if max(image.size.width, image.size.height) <= longestSide && image.scale == 1 && image.imageOrientation == .up {
            ready = image
        } else {
            ready = resized(image)
        }
        for quality in [0.7, 0.5, 0.35] {
            if let data = ready.jpegData(compressionQuality: quality), data.count <= limit { return data }
        }
        return nil
    }

    static func save(_ image: UIImage) -> String? {
        guard let directory, let data = jpeg(image) else { return nil }
        let name = UUID().uuidString + ".jpg"
        do {
            try data.write(to: directory.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return name
        } catch {
            return nil
        }
    }

    nonisolated static func saveAsync(_ image: UIImage) async -> String? {
        await Task.detached(priority: .userInitiated) { save(image) }.value
    }

    static func data(_ name: String) -> Data? {
        directory.flatMap { try? Data(contentsOf: $0.appending(path: name)) }
    }

    nonisolated static func dataAsync(_ name: String) async -> Data? {
        await Task.detached(priority: .utility) { data(name) }.value
    }

    static let thumbnails = Thumbnails()

    static func remove(_ name: String) {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory.appending(path: name))
    }
}

/// Small decoded copies of saved photos for conversation bubbles. Decoding a 1600 px JPEG
/// in a view body stalls scrolling, so this reads and downsamples off the main thread.
actor Thumbnails {
    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    func image(_ name: String, pixels: CGFloat) -> UIImage? {
        let key = "\(name)@\(Int(pixels))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let url = PhotoStore.directory?.appending(path: name),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumbnail = PhotoStore.downsample(source, pixels: pixels) else { return nil }
        let cost = thumbnail.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(thumbnail, forKey: key, cost: cost)
        return thumbnail
    }
}

extension AppModel {
    var relay: RelayCache { state.relay ?? RelayCache() }

    /// Every project with a thread, by project name.
    var threads: [AgentThread] {
        relayHosts.flatMap { host in host.bindings.map { AgentThread(binding: $0, host: host) } }
            .sorted { $0.binding.project.localizedStandardCompare($1.binding.project) == .orderedAscending }
    }

    func binding(for project: UUID) -> (ThreadBinding, Workstation)? {
        for host in relayHosts {
            if let binding = host.bindings.first(where: { $0.projectID == project }) { return (binding, host) }
        }
        return nil
    }

    func conversation(_ project: UUID) -> [Exchange] { conversations[project] ?? [] }

    // Keeping the relay current

    /// Sends what waits on this iPhone, then reads the workstations and the transcript.
    /// An older server without the relay leaves the ledger sync untouched.
    func refreshRelay(api: API, session: StoredSession) async throws {
        guard !relayRefreshing else {
            // Only for something to send. Polling reads again soon anyway, and must not keep a slow refresh going.
            if relay.outbox.contains(where: { $0.refused == nil }) { relayRefreshAgain = true }
            return
        }
        relayRefreshing = true
        defer { relayRefreshing = false }
        repeat {
            relayRefreshAgain = false
            try await refreshRelayOnce(api: api, session: session)
        } while relayRefreshAgain && isOpen(session) && !pauseSync
    }

    private func refreshRelayOnce(api: API, session: StoredSession) async throws {
        do {
            for id in relay.outbox.map(\.id) {
                guard isOpen(session) else { return }
                // Discarded, changed or refused while an earlier one was sent.
                guard let queued = relay.outbox.first(where: { $0.id == id }), queued.refused == nil else { continue }
                let photo: Data?
                if let file = queued.photo {
                    photo = await PhotoStore.dataAsync(file)
                } else {
                    photo = nil
                }
                guard isOpen(session), relay.outbox.contains(queued) else { continue }
                if queued.photo != nil, photo == nil {
                    try updateOutbox(for: session) { $0.mark(queued.id, refused: "photo_missing") }
                    continue
                }
                do {
                    try await api.send(queued, photo: photo, token: session.token)
                    try updateOutbox(for: session) { relay in
                        relay.outbox.removeAll { $0.id == queued.id }
                        if let name = queued.photo { relay.photos[queued.id] = name }
                    }
                } catch PartRunError.refused(let code) {
                    try updateOutbox(for: session) { $0.mark(queued.id, refused: code) }
                }
            }
            let hosts = try await api.workstations(token: session.token)
            var cursor = relay.cursor
            var pages: [RelayFeed] = []
            for _ in 0..<10 {
                let page = try await api.relay(after: cursor, token: session.token)
                pages.append(page)
                cursor = page.cursor
                if page.events.count < 200 { break }
            }
            guard isOpen(session) else { return }
            let hasNewEvents = pages.contains { !$0.events.isEmpty } || cursor > relay.cursor
            let topologyChanged = !Self.sameHostTopology(relay.hosts, hosts)
            let live = Set(state.workspace.projects?.map(\.id) ?? [])
            let hasOrphanedOutbox = !live.isEmpty && relay.outbox.contains {
                $0.refused == "not_bound" && !live.contains($0.projectID)
            }
            updateLiveHosts(hosts)
            guard hasNewEvents || topologyChanged || hasOrphanedOutbox else { return }
            try updateOutbox(for: session, deferred: true) { relay in
                relay.hosts = hosts
                pages.forEach { relay.append($0) }
                // A project deleted elsewhere takes its unsent messages with it.
                if !live.isEmpty {
                    for gone in relay.outbox where gone.refused == "not_bound" && !live.contains(gone.projectID) {
                        if let name = gone.photo { PhotoStore.remove(name) }
                    }
                    relay.outbox.removeAll { $0.refused == "not_bound" && !live.contains($0.projectID) }
                }
                // Photos follow their message out of the kept transcript.
                if relay.events.count >= RelayCache.kept {
                    let kept = Set(relay.events.compactMap(\.messageID))
                    for (id, name) in relay.photos where !kept.contains(id) {
                        PhotoStore.remove(name)
                        relay.photos[id] = nil
                    }
                }
            }
        } catch PartRunError.unauthorized {
            throw PartRunError.unauthorized
        } catch let error as URLError {
            throw error
        } catch {
            // An older server has no relay. The ledger synced, and that is what matters here.
        }
    }

    /// The conversation polls this while it is on screen.
    func refreshRelay() async {
        guard let session, !pauseSync, let api = try? API(session.endpoint.absoluteString) else { return }
        do {
            // By itself, so leaving the conversation doesn't cancel it and look like a lost connection.
            try await Task { try await refreshRelay(api: api, session: session) }.value
            guard isOpen(session), !pauseSync else { return }
            connected = true
            // A question can expire between changes.
            countWaiting()
        } catch PartRunError.unauthorized {
            await sync()
        } catch {
            if isOpen(session) { connected = false }
        }
    }

    /// True when host IDs, names, online states and thread bindings are identical (ignoring heartbeat `seen` ticks).
    private static func sameHostTopology(_ lhs: [Workstation], _ rhs: [Workstation]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { a, b in
            a.id == b.id && a.name == b.name && a.online == b.online && a.bindings == b.bindings
        }
    }

    private func updateOutbox(for session: StoredSession, deferred: Bool = false, _ change: (inout RelayCache) -> Void) throws {
        var next = state
        var cache = next.relay ?? RelayCache()
        change(&cache)
        guard cache != next.relay else { return }
        next.relay = cache
        if deferred {
            replace(next, for: session, deferred: true)
        } else {
            try replace(next, for: session)
        }
    }

    // Messages

    /// Saves the message on this iPhone (encoding any photo off the main actor) and sends it when it can.
    func sendMessage(project: UUID, text: String, photo: UIImage?) async -> LocalizedStringResource? {
        guard let session else { return "error.session" }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...AgentDraft.messageLimit).contains(text.unicodeScalars.count) else { return "agent.tooLong" }
        guard let binding = binding(for: project)?.0 else { return "agent.notBound" }
        var name: String?
        if let photo {
            guard let saved = await PhotoStore.saveAsync(photo) else { return "agent.photoFailed" }
            name = saved
        }
        do {
            try updateOutbox(for: session) {
                $0.outbox.append(QueuedMessage(projectID: project, bindingID: binding.id, text: text, photo: name))
            }
        } catch {
            if let name { PhotoStore.remove(name) }
            return "error.storage"
        }
        Task { await refreshRelay() }
        return nil
    }

    func discard(_ queued: QueuedMessage) {
        guard let session else { return }
        do {
            try updateOutbox(for: session) { $0.outbox.removeAll { $0.id == queued.id } }
            if let name = queued.photo { PhotoStore.remove(name) }
        } catch { report(error) }
    }

    /// Sends a refused message to the project's current thread, after the engineer looked at it.
    func retry(_ queued: QueuedMessage) {
        guard let session else { return }
        let binding = relay.binding(for: queued.projectID)?.0
        do {
            try updateOutbox(for: session) { relay in
                guard let i = relay.outbox.firstIndex(where: { $0.id == queued.id }) else { return }
                relay.outbox[i].refused = binding == nil ? "not_bound" : nil
                relay.outbox[i].bindingID = binding?.id
            }
        } catch { report(error) }
        Task { await refreshRelay() }
    }

    func cancel(message: UUID) async -> LocalizedStringResource? {
        await online { api, session in try await api.cancel(message: message, token: session.token) }
    }

    func resend(message: UUID) async -> LocalizedStringResource? {
        await online { api, session in try await api.resend(message: message, token: session.token) }
    }

    /// Answers go straight to the server. An answer saved for later could reach an agent that stopped waiting.
    func answer(_ request: UUID, with answer: API.Answer) async -> LocalizedStringResource? {
        await online { api, session in try await api.answer(request, with: answer, token: session.token) }
    }

    // Computers

    var computers: [Computer] { relay.computers ?? [] }

    func loadComputers() async -> LocalizedStringResource? {
        await reading { api, session in
            let rows = try await api.computers(token: session.token)
            try updateOutbox(for: session, deferred: true) { $0.computers = rows }
        }
    }

    func connectCode() async -> Result<API.ConnectCode, AgentFailure> {
        var code: API.ConnectCode?
        let failure = await reading(rejected: "computers.tooMany") { api, session in
            code = try await api.connectCode(token: session.token)
        }
        return code.map(Result.success) ?? .failure(.init(failure ?? "error.connection"))
    }

    /// Turning messages off ends the computer's relay access and unbinds its threads.
    func setMessages(_ on: Bool, for computer: Computer) async -> LocalizedStringResource? {
        let failure = await online { api, session in
            try await api.setMessages(on, computer: computer.id, token: session.token)
        }
        _ = await loadComputers()
        return failure
    }

    func disconnect(_ computer: Computer) async -> LocalizedStringResource? {
        let failure = await online { api, session in
            try await api.disconnect(computer: computer.id, token: session.token)
        }
        _ = await loadComputers()
        return failure
    }

    /// `partrun login CODE`, naming the server when it isn't the hosted one.
    func connectCommand(_ code: String) -> String {
        guard let server = session?.endpoint.absoluteString, server != API.hosted else { return "partrun login \(code)" }
        return "partrun login \(code) --server \(server)"
    }

    /// A request that changes nothing else on this iPhone. A server without these routes answers 404.
    private func reading(rejected: LocalizedStringResource = "computers.oldServer",
                         _ work: (API, StoredSession) async throws -> Void) async -> LocalizedStringResource? {
        guard let session, let api = try? API(session.endpoint.absoluteString) else { return "error.session" }
        do {
            try await work(api, session)
            return nil
        } catch PartRunError.rejected {
            return rejected
        } catch PartRunError.unauthorized {
            return "error.session"
        } catch let error as URLError {
            return error.code == .cancelled ? nil : "agent.offline"
        } catch {
            return "error.connection"
        }
    }

    func unbind(_ binding: ThreadBinding) async -> LocalizedStringResource? {
        await online { api, session in try await api.unbind(binding.id, token: session.token) }
    }

    private func online(_ work: (API, StoredSession) async throws -> Void) async -> LocalizedStringResource? {
        guard let session, let api = try? API(session.endpoint.absoluteString) else { return "error.session" }
        var failure: LocalizedStringResource?
        do {
            try await work(api, session)
        } catch PartRunError.refused(let code) {
            failure = Self.message(for: code)
        } catch PartRunError.rejected {
            failure = "agent.missing"
        } catch PartRunError.unauthorized {
            await sync()
            return "error.session"
        } catch is URLError {
            return "agent.offline"
        } catch {
            return "error.connection"
        }
        // Show what changed, including an expiry the server just recorded.
        try? await refreshRelay(api: api, session: session)
        return failure
    }

    static func message(for code: String) -> LocalizedStringResource {
        switch code {
        case "request_expired": "agent.request.expiredError"
        case "request_closed": "agent.request.closed"
        case "message_closed": "agent.message.closed"
        case "not_bound": "agent.notBound"
        case "binding_changed": "agent.bindingChanged"
        case "queue_full": "agent.queueFull"
        case "invalid_answer": "agent.invalidAnswer"
        case "invalid_photo", "photo_missing": "agent.photoFailed"
        default: "agent.missing"
        }
    }

    // Ledger changes from the Agent and Projects tabs

    func approve(_ proposal: Proposal) -> LocalizedStringResource? {
        enqueue(LedgerCommand(type: .approve, proposalID: proposal.id), label: proposal.code)
    }

    func reject(_ proposal: Proposal) -> LocalizedStringResource? {
        enqueue(LedgerCommand(type: .reject, proposalID: proposal.id), label: proposal.code)
    }

    func rename(_ project: Project, to name: String) -> LocalizedStringResource? {
        guard let id = project.projectID else { return "error.session" }
        return enqueue(LedgerCommand(type: .renameProject, name: name, projectID: id), label: name)
    }

    func delete(_ project: Project) -> LocalizedStringResource? {
        guard let id = project.projectID else { return "error.session" }
        if let failure = enqueue(LedgerCommand(type: .deleteProject, projectID: id), label: project.name) { return failure }
        // Its unsent messages have nowhere to go.
        if let session {
            let dropped = relay.outbox.filter { $0.projectID == id }
            try? updateOutbox(for: session) { $0.outbox.removeAll { $0.projectID == id } }
            dropped.compactMap(\.photo).forEach(PhotoStore.remove)
        }
        return nil
    }
}

struct AgentThread: Identifiable {
    let binding: ThreadBinding
    let host: Workstation

    var id: UUID { binding.id }
}

struct AgentFailure: Error {
    let message: LocalizedStringResource
    init(_ message: LocalizedStringResource) { self.message = message }
}

private extension RelayCache {
    mutating func mark(_ id: UUID, refused code: String) {
        if let i = outbox.firstIndex(where: { $0.id == id }) { outbox[i].refused = code }
    }
}
