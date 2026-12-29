import Foundation
import Network
import Observation
import UIKit

@MainActor
@Observable
final class AppModel {
    struct Recovery: Identifiable, Equatable {
        let id = UUID()
        let key: String
    }

    enum SyncStatus: Equatable {
        case paused, syncing, offline, current
    }

    private(set) var session: StoredSession?
    private(set) var state = OfflineState() {
        didSet {
            guard state != oldValue else { return }
            syncDerivedMetadata(hostsChanged: state.relay?.hosts != oldValue.relay?.hosts)
            if state.workspace != oldValue.workspace || state.pending != oldValue.pending || state.edits != oldValue.edits {
                refresh()
            }
            if state.relay != oldValue.relay { refreshConversations() }
            countWaiting()
        }
    }
    /// Granular `Equatable` projections so views don't re-evaluate on unrelated `state` writes (e.g. relay polls).
    private(set) var syncedAt: Date?
    private(set) var unsentCount = 0
    private(set) var refusedPurchases: [Purchase] = []
    private(set) var pendingEdits: [QueuedEdit] = []
    private(set) var features: Set<String> = []
    private(set) var reminder: NearbyReminder?
    private(set) var relayHosts: [Workstation] = []
    /// Derived from `state` once per change, so list rows never filter while drawing.
    private(set) var parts: [PartStatus] = []
    private(set) var projects: [Project] = []
    /// Precomputed tags and currencies so views don't rescan and sort all parts inside `body`.
    private(set) var tags: [String] = []
    private(set) var currencies: [String] = []
    /// Changes agents proposed, as the queued edits leave them.
    private(set) var proposals: [Proposal] = []
    /// Saved shops and the run through them, as the queued edits leave them.
    private(set) var shops: [Shop] = []
    private(set) var itinerary = Itinerary(shops: [], stops: [], parts: [])
    /// Print and build plans, as the queued edits leave them.
    private(set) var builds: [Build] = []
    /// One per live project with a plan or a printed part, read against its BOM lines.
    private(set) var workshops: [Workshop] = []
    /// Every project's exchanges with its agent, rebuilt only when the relay or the connection changes.
    private(set) var conversations: [UUID: [Exchange]] = [:]
    /// Questions, approvals and proposals that wait for the engineer. The Agent tab shows the count.
    private(set) var waitingOnEngineer = 0
    private(set) var busy = false
    private(set) var syncing = false
    var connected = false {
        didSet { if connected != oldValue { refreshConversations() } }
    }
    private(set) var error: LocalizedStringResource?
    /// False when the container denies Keychain access, so the session ends with the process.
    private(set) var keychainSaved = false
    /// Held back from the server for a few seconds so a slip at the counter costs nothing.
    private(set) var undoable: Purchase?
    private(set) var undoWindow: ClosedRange<Date> = Date.distantPast...Date.distantPast
    var recovery: Recovery?
    var pauseSync = false {
        didSet { if !pauseSync { Task { await sync() } } }
    }

    @ObservationIgnored private lazy var database = try? OfflineDatabase()
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var signingOut = false
    /// A new recovery key was sent, and the answer decides whether this session still works.
    /// Until then a refused session says nothing, so syncing waits.
    @ObservationIgnored private var replacingKey = false
    /// Someone asked for a sync while one was running.
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var hold: Task<Void, Never>?
    /// One relay refresh at a time. The conversation polls while the ledger syncs.
    @ObservationIgnored var relayRefreshing = false
    /// Someone asked for a refresh while one was running, such as for a message written meanwhile.
    @ObservationIgnored var relayRefreshAgain = false
    /// One update of the nearby reminder at a time, and whether something changed during it.
    @ObservationIgnored var reminderUpdating = false
    @ObservationIgnored var reminderUpdateAgain = false
    /// The model last opened, so going back to it is instant.
    @ObservationIgnored var loadedModel: LoadedModel?
    /// 3D models saved on this iPhone, by SHA-256, with their size.
    var savedModels: [String: Int] = [:]
    /// What the server keeps, once the Storage page has asked.
    var storage: ServerStorage?
    @ObservationIgnored var keepingModels = false
    @ObservationIgnored var keepModelsAgain = false
    /// The nearby reminder. Previews have none.
    @ObservationIgnored private(set) var reminders: ReminderCenter?
    /// A stop to open, from a tapped reminder.
    var openStop: UUID?

    var syncStatus: SyncStatus {
        if pauseSync { return .paused }
        if syncing { return .syncing }
        return connected ? .current : .offline
    }

    init() {
        if let restored = SessionVault.load(), let database,
           let saved = try? database.load(restored.cacheKey) {
            session = restored
            state = saved
            keychainSaved = true
            syncDerivedMetadata()
            refresh()
            refreshConversations()
            countWaiting()
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let reachable = path.status == .satisfied
            Task { @MainActor [weak self] in
                if reachable {
                    await self?.sync()
                } else {
                    self?.connected = false
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "PartRun.Network"))
        let reminders = ReminderCenter()
        reminders.open = { [weak self] shop in self?.openStop = shop }
        self.reminders = reminders
    }

    #if DEBUG
    /// Sample data for previews. Touches no network, Keychain or disk.
    init(preview state: OfflineState, connected: Bool = true) {
        pauseSync = !connected
        self.state = state
        self.connected = connected
        syncDerivedMetadata()
        refresh()
        refreshConversations()
        countWaiting()
    }
    #endif

    deinit { monitor.cancel() }

    /// Drops the in-memory 3D model cache when iOS asks for memory.
    /// Any open `ModelStage` keeps its own strong reference until closed.
    func releaseCachedModel() { loadedModel = nil }

    func part(_ id: Part.ID) -> PartStatus? { parts.first { $0.id == id } }

    private func syncDerivedMetadata(hostsChanged: Bool = true) {
        syncedAt = state.syncedAt
        unsentCount = state.unsent
        refusedPurchases = state.refused
        pendingEdits = state.edits ?? []
        features = Set(state.workspace.features ?? [])
        reminder = state.reminder
        if hostsChanged { relayHosts = state.relay?.hosts ?? [] }
    }

    /// Updates live workstation heartbeats in memory without triggering a full SQLite rewrite or BOM refresh.
    func updateLiveHosts(_ hosts: [Workstation]) {
        guard hosts != relayHosts else { return }
        relayHosts = hosts
    }

    private func refresh() {
        let queued = Dictionary(grouping: state.pending, by: \.partID)
        let workspace = state.projected
        parts = workspace.parts.map { PartStatus(part: $0, queued: queued[$0.id] ?? []) }
        let names = Set(workspace.parts.flatMap { $0.requirements.map(\.project) } + (workspace.projects?.map(\.name) ?? []))
        projects = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
            Project(name: name, parts: parts.filter { status in
                status.part.requirements.contains { $0.project == name }
            }, projectID: workspace.projects?.first { $0.name == name }?.id)
        }
        proposals = workspace.proposals ?? []
        shops = workspace.shops ?? []
        itinerary = Itinerary(shops: shops, stops: workspace.stops ?? [], parts: parts)
        builds = workspace.builds ?? []
        workshops = Workshop.all(in: workspace)
        var seenTags = Set<String>()
        tags = parts.flatMap(\.part.tagNames)
            .filter { seenTags.insert($0.lowercased()).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let usedCurrencies = parts.flatMap { status in
            [status.part.price?.currency].compactMap { $0 } + (status.part.lots ?? []).compactMap(\.currency)
        }
        currencies = Set(usedCurrencies).sorted()
    }

    private func refreshConversations() {
        let relay = state.relay ?? RelayCache()
        conversations = Conversation.all(relay, online: connected)
    }

    /// Views that show only the count redraw only when it changes.
    func countWaiting() {
        let bound = Set(relayHosts.flatMap { $0.bindings.map(\.projectID) })
        let open = bound.reduce(0) { total, project in
            total + conversation(project).reduce(0) { $0 + $1.openRequests }
        }
        let count = proposals.count + open
        if count != waitingOnEngineer { waitingOnEngineer = count }
    }

    func open(server: String, key: String?) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            guard let database else { throw PartRunError.storage }
            let api = try API(server)
            try await api.checkServer()
            let login: API.Login
            if let key {
                let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard key.count == 81, key.hasPrefix("prk1.") else { throw PartRunError.invalidKey }
                login = try await api.recover(key)
            } else {
                login = try await api.create(device: DeviceVault.id() ?? UIDevice.current.identifierForVendor ?? UUID())
            }
            let newSession = StoredSession(endpoint: api.endpoint, accountID: login.accountID, token: login.token)
            // The server's address can change. Its accounts and their unsent purchases don't.
            try database.adopt(account: newSession.accountID, as: newSession.cacheKey)
            let cached = try database.load(newSession.cacheKey)
            keep(newSession)
            // An ended session leaves these behind, and the next account may be another one.
            storage = nil
            savedModels = [:]
            loadedModel = nil
            UserDefaults.standard.set(api.endpoint.absoluteString, forKey: "lastServer")
            state = cached
            recovery = login.recoveryKey.map { Recovery(key: $0) }
            await sync()
        } catch {
            report(error)
        }
    }

    private func keep(_ newSession: StoredSession) {
        do {
            try SessionVault.save(newSession)
            keychainSaved = true
        } catch {
            // LiveContainer can deny guest Keychain access. Keep this session in memory.
            keychainSaved = false
        }
        session = newSession
    }

    // Replacing the recovery key

    enum KeyChange {
        /// The computers that lost access, by name.
        case done([String])
        /// Nothing changed, and this attempt is over.
        case expired
        /// Nothing changed. The same new key can be sent again.
        case refused(LocalizedStringResource)
        /// Either key might be the one that works.
        case unsure(LocalizedStringResource)
    }

    /// Older servers can't replace a key.
    var takesKeyChange: Bool { features.contains("recovery") }

    func startKeyChange(current key: String) async -> Result<String, AgentFailure> {
        guard let session, let api = try? API(session.endpoint.absoluteString) else { return .failure(.init("error.session")) }
        do {
            let new = try await api.startKeyChange(current: key, token: session.token)
            // Names the computers that will need connecting again if the last answer gets lost.
            _ = await loadComputers()
            return .success(new)
        } catch PartRunError.refused {
            return .failure(.init("recovery.replace.wrong"))
        } catch PartRunError.unauthorized {
            await sync()
            return .failure(.init("error.session"))
        } catch {
            return .failure(.init(Self.keyChangeMessage(error)))
        }
    }

    func confirmKeyChange(_ key: String) async -> KeyChange {
        guard let session, let api = try? API(session.endpoint.absoluteString) else { return .refused("error.session") }
        replacingKey = true
        do {
            let change = try await api.confirmKeyChange(key, token: session.token)
            return finishKeyChange(token: change.token, computers: change.computers, from: session)
        } catch PartRunError.refused(let code) {
            settleKeyChange()
            return code == "change_expired" ? .expired : .refused("recovery.replace.mismatch")
        } catch PartRunError.rateLimited {
            // Turned away before the key was looked at.
            return .unsure("error.rateLimit")
        } catch {
            // The answer got lost, or an earlier one did and this session has already ended. Only the new key can tell.
            do {
                let login = try await api.recover(key)
                return finishKeyChange(token: login.token, computers: computers.map(\.name), from: session)
            } catch PartRunError.invalidKey {
                return .unsure("recovery.replace.notYet")
            } catch {
                return .unsure("recovery.replace.unsure")
            }
        }
    }

    /// Same server and account, so everything saved on this iPhone stays where it is.
    private func finishKeyChange(token: String, computers: [String], from old: StoredSession) -> KeyChange {
        keep(StoredSession(endpoint: old.endpoint, accountID: old.accountID, token: token))
        settleKeyChange()
        Task { _ = await loadComputers() }
        return .done(computers)
    }

    /// Syncing goes on, and finds out by itself if this session was ended after all.
    func settleKeyChange() {
        guard replacingKey else { return }
        replacingKey = false
        Task { await sync() }
    }

    private static func keyChangeMessage(_ error: Error) -> LocalizedStringResource {
        switch error {
        case PartRunError.rateLimited: "error.rateLimit"
        case is URLError: "agent.offline"
        default: "error.connection"
        }
    }

    @discardableResult
    func record(_ status: PartStatus, quantity: Int, paid: String? = nil, currency: String? = nil) -> Bool {
        let part = status.part
        guard let session, !busy else { error = "error.session"; return false }
        guard Purchase.quantities.contains(quantity) else { return false }
        guard let current = self.part(part.id), status.stillApplies(to: current) else {
            error = "purchase.scopeChanged"
            return false
        }
        let purchase = Purchase(partID: part.id, quantity: quantity, lineIDs: status.purchaseLineIDs, code: part.code,
                                paid: paid, currency: paid == nil ? nil : currency)
        do {
            var next = state
            next.pending.append(purchase)
            try replace(next, for: session)
        } catch {
            report(error)
            return false
        }
        error = nil
        let seconds: TimeInterval = UIAccessibility.isVoiceOverRunning ? 20 : 6
        let start = Date.now
        undoWindow = start...start.addingTimeInterval(seconds)
        undoable = purchase
        hold?.cancel()
        hold = Task {
            // A VoiceOver user needs time to reach the button.
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            undoable = nil
            await sync()
        }
        // Anything recorded before this one is final now.
        Task { await sync() }
        return true
    }

    func canUndo(_ purchase: Purchase) -> Bool { purchase.attempted != true }

    func undo(_ id: Purchase.ID) {
        guard let session, let purchase = state.pending.first(where: { $0.id == id }), canUndo(purchase) else { return }
        do {
            var next = state
            next.pending.removeAll { $0.id == id }
            try replace(next, for: session)
            if undoable?.id == id {
                hold?.cancel()
                undoable = nil
            }
        } catch {
            report(error)
        }
    }

    /// Returns why the edit wasn't saved, or nil when it was.
    func enqueue(_ command: LedgerCommand, label: String) -> LocalizedStringResource? {
        enqueue([command], label: label)
    }

    /// Several edits saved together, such as a whole plate or every proposal of an import.
    func enqueue(_ commands: [LedgerCommand], label: String) -> LocalizedStringResource? {
        guard let session, !busy else { return "error.session" }
        // Later edits may build on the refused one.
        guard state.edits?.first?.rejected != true else { return "ledger.conflict" }
        guard !commands.isEmpty else { return nil }
        var next = state
        let earlier = state.pending.map(\.id)
        next.edits = (next.edits ?? []) + commands.map { QueuedEdit(command: $0, label: label, earlierPurchases: earlier) }
        do {
            try replace(next, for: session)
            Task { await sync() }
            return nil
        } catch {
            return "error.storage"
        }
    }

    func resolve(_ refused: Purchase, retry: Bool) {
        guard let session, !syncing, !busy,
              let index = state.pending.firstIndex(where: { $0.id == refused.id && $0.rejected == true }) else { return }
        var next = state
        if retry { next.pending[index].rejected = nil } else { next.pending.remove(at: index) }
        do {
            try replace(next, for: session)
            Task { await sync() }
        } catch { report(error) }
    }

    func resolveConflict(reapply: Bool, projectName: String? = nil) {
        guard let session, !syncing, !busy, var edits = state.edits,
              let edit = edits.first, edit.rejected else { return }
        if let projectName, edit.command.type == .project || edit.command.type == .renameProject {
            // A rejected create has no committed ID. Preserve that ID because
            // queued lines already reference it.
            edits[0].command.name = projectName
            edits[0].rejected = false
        } else if reapply {
            guard edit.command.type == .editLine,
                  let revision = conflictLine?.revision else { return }
            edits[0].command.id = UUID()
            edits[0].command.baseRevision = revision
            edits[0].rejected = false
        } else {
            guard !hasDependentLines else { return }
            edits.removeFirst()
        }
        var next = state
        next.edits = edits
        do {
            try replace(next, for: session)
            Task { await sync() }
        } catch { report(error) }
    }

    var hasDependentLines: Bool {
        guard let first = state.edits?.first, first.command.type == .project else { return false }
        return state.edits?.contains { $0.command.projectID == first.command.id } == true
    }

    var conflictLine: Part.Requirement? {
        guard let id = state.edits?.first?.command.lineID else { return nil }
        let partID = state.edits?.first?.command.partID
        return state.workspace.parts.filter { $0.id == partID }.flatMap(\.requirements).first { $0.lineID == id }
    }

    /// Runs on by itself: the view that asked can go away, and its cancellation must not look like a lost connection
    /// or stop what others are waiting for.
    func sync() async { await Task { await syncNow() }.value }

    private func syncNow() async {
        // The running sync may be past the point where it would notice what this one is for,
        // such as a purchase whose undo time just ended.
        guard !syncing else {
            syncAgain = true
            return
        }
        guard session != nil, !pauseSync, !signingOut, !replacingKey else { return }
        syncing = true
        defer { syncing = false }
        repeat {
            syncAgain = false
            await syncOnce()
        } while syncAgain && (!connected || state.hasWork(held: undoable?.id))
    }

    private func syncOnce() async {
        guard let session, !pauseSync, !signingOut, !replacingKey else { return }
        do {
            let api = try API(session.endpoint.absoluteString)
            var refreshed = false
            while !pauseSync {
                if let edit = state.nextEdit {
                    var rejected = false
                    do {
                        try await api.submit(edit.command, token: session.token)
                    } catch PartRunError.rejected {
                        rejected = true
                    }
                    // An interrupted refresh leaves the identical command available to retry.
                    let updated = try await api.workspace(token: session.token)
                    var next = state
                    next.workspace = updated
                    next.syncedAt = .now
                    if rejected { next.edits?[0].rejected = true }
                    else { next.edits?.removeFirst() }
                    try replace(next, for: session)
                    refreshed = true
                    continue
                }
                if let purchase = state.nextPurchase(held: undoable?.id) {
                    if canUndo(purchase) {
                        var next = state
                        for i in next.pending.indices where next.pending[i].id == purchase.id {
                            next.pending[i].attempted = true
                        }
                        try replace(next, for: session)
                    }
                    do {
                        let updated = try await api.purchase(purchase, token: session.token)
                        var next = state
                        next.workspace = updated
                        next.syncedAt = .now
                        next.pending.removeAll { $0.id == purchase.id }
                        try replace(next, for: session)
                        refreshed = true
                    } catch PartRunError.rejected {
                        var next = state
                        for i in next.pending.indices where next.pending[i].id == purchase.id {
                            next.pending[i].rejected = true
                        }
                        try replace(next, for: session)
                    }
                    continue
                }
                if refreshed { break }
                let updated = try await api.workspace(token: session.token)
                var next = state
                next.workspace = updated
                next.syncedAt = .now
                replace(next, for: session, deferred: true)
                refreshed = true
            }
            if !pauseSync { try await refreshRelay(api: api, session: session) }
            connected = !pauseSync
            if state.edits?.first?.rejected == true { error = "ledger.conflict" }
            else { error = state.refused.isEmpty ? nil : "purchase.refused" }
            await updateReminder()
            if connected { Task { await keepModels() } }
        } catch PartRunError.unauthorized where replacingKey || self.session?.token != session.token {
            // A replaced recovery key ended the session this sync began with. The new one takes over from here.
            connected = false
            syncAgain = true
        } catch PartRunError.unauthorized {
            // Keep the cached queue isolated to this account so recovery can replay it.
            try? SessionVault.clear()
            keychainSaved = false
            hold?.cancel()
            undoable = nil
            self.session = nil
            connected = false
            error = "error.session"
        } catch let syncError {
            connected = false
            if !(syncError is URLError) { report(syncError) }
        }
    }

    func signOut() async {
        guard let session, !syncing, !busy else { return }
        signingOut = true
        defer { signingOut = false }
        busy = true
        defer { busy = false }
        do {
            let api = try API(session.endpoint.absoluteString)
            do {
                try await api.revoke(token: session.token)
            } catch PartRunError.unauthorized {
                // An expired session is already unusable.
            } catch is URLError {
                // Never trap someone in a session whose server is gone. The token expires by itself.
            }
            if keychainSaved { try SessionVault.clear() }
            keychainSaved = false
            hold?.cancel()
            undoable = nil
            let unsent = state.unsent > 0
            reminders?.disarm()
            self.session = nil
            storage = nil
            savedModels = [:]
            state = OfflineState()
            connected = false
            error = nil
            loadedModel = nil
            // Unsent purchases wait here until this account is opened again. Photo and model files stay too: another
            // account's unsent photo or the last copy of a 3D model may be among them.
            if !unsent { try database?.clear(session.cacheKey) }
        } catch {
            report(error)
        }
    }

    func clearError() { error = nil }

    /// Whether this work still belongs to the open session. It may have ended while a request was under way.
    func isOpen(_ session: StoredSession) -> Bool { self.session?.token == session.token }

    /// Refuses to write for an account that is no longer open. `next` was made from the state on screen, so it would
    /// replace the closed account's saved purchases with nothing, or with another account's.
    func replace(_ next: OfflineState, for session: StoredSession) throws {
        guard self.session?.cacheKey == session.cacheKey else { throw PartRunError.unauthorized }
        guard let database else { throw PartRunError.storage }
        try database.save(next, key: session.cacheKey)
        state = next
    }

    /// Persists non-critical background sync updates off the main actor.
    func replace(_ next: OfflineState, for session: StoredSession, deferred: Bool) {
        if deferred {
            guard self.session?.cacheKey == session.cacheKey else { return }
            database?.saveInBackground(next, key: session.cacheKey)
            state = next
        } else {
            try? replace(next, for: session)
        }
    }

    func report(_ issue: Error) {
        switch issue {
        case PartRunError.invalidServer: error = "error.serverURL"
        case PartRunError.invalidKey: error = "error.key"
        case PartRunError.storage: error = "error.storage"
        case PartRunError.rateLimited: error = "error.rateLimit"
        case PartRunError.refused("too_many_accounts"): error = "error.tooManyAccounts"
        case PartRunError.refused("signups_full"): error = "error.signupsFull"
        case PartRunError.refused("signup_closed"): error = "error.signupClosed"
        default: error = "error.connection"
        }
    }
}
