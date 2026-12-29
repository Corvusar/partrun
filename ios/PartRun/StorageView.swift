import SwiftUI

/// What the server keeps for this account. Sizes in bytes.
struct ServerStorage: Decodable, Equatable {
    struct Model: Decodable, Equatable {
        let projectID: UUID
        let project: String
        let sha256: String
        /// Zero once the server has dropped its copy.
        let stored: Int
    }

    let limit: Int
    let used: Int
    let models: [Model]
}

/// One project's 3D model and who has it.
struct StoredModel: Identifiable, Equatable {
    let project: UUID
    let name: String
    let sha: String
    let onServer: Int
    let onPhone: Int

    var id: UUID { project }
}

extension AppModel {
    /// Older servers keep every model and can't delete one.
    var takesStorage: Bool { features.contains("storage") }

    /// The models this account's projects use.
    var currentModels: Set<String> { Set(builds.compactMap(\.model?.sha256)) }

    /// Models the engineer deleted from this iPhone, and whether the server has heard. They download again only when opened.
    private func droppedModels(_ account: String) -> [String: Bool] {
        UserDefaults.standard.dictionary(forKey: "droppedModels." + account) as? [String: Bool] ?? [:]
    }

    private func setDropped(_ sha: String, _ told: Bool?, account: String) {
        var dropped = droppedModels(account)
        dropped[sha] = told
        UserDefaults.standard.set(dropped, forKey: "droppedModels." + account)
    }

    private func listModels() async {
        guard let account = session?.accountID else { return }
        let found = await ModelFiles.saved(account, current: currentModels)
        if session?.accountID == account { savedModels = found }
    }

    var storedModels: [StoredModel] {
        (storage?.models ?? [])
            .map { StoredModel(project: $0.projectID, name: $0.project, sha: $0.sha256, onServer: $0.stored,
                               onPhone: savedModels[$0.sha256] ?? 0) }
            .filter { $0.onServer > 0 || $0.onPhone > 0 }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Saves every model on this iPhone, and tells the server which ones are here. Only those may make room there.
    func keepModels() async {
        await listModels()
        guard !keepingModels else {
            keepModelsAgain = true
            return
        }
        keepingModels = true
        defer { keepingModels = false }
        repeat {
            keepModelsAgain = false
            await keepModelsOnce()
        } while keepModelsAgain
    }

    private func keepModelsOnce() async {
        guard takesStorage, let session, let api = try? API(session.endpoint.absoluteString) else { return }
        let account = session.accountID
        for build in builds {
            guard self.session?.token == session.token, !pauseSync else { return }
            guard let item = build.model else { continue }
            let sha = item.sha256
            do {
                // First, because a deleted copy can still be on its way out.
                if let told = droppedModels(account)[sha] {
                    if !told {
                        try await api.keep(model: sha, project: build.projectID, false, token: session.token)
                        setDropped(sha, true, account: account)
                    }
                } else if savedModels[sha] != nil {
                    if item.kept != true { try await api.keep(model: sha, project: build.projectID, true, token: session.token) }
                } else if item.stored == true {
                    let data = try await api.model(project: build.projectID, token: session.token, quietly: true)
                    // Replaced since the last sync. The next one brings the new hash.
                    guard ModelFiles.matches(data, sha) else { continue }
                    // Signed out while it downloaded: saving would clean up against an empty list.
                    guard self.session?.token == session.token else { return }
                    try await ModelFiles.save(data, as: sha, account: account, keeping: currentModels)
                    await listModels()
                    try await api.keep(model: sha, project: build.projectID, true, token: session.token)
                }
            } catch is URLError {
                return
            } catch {
                // One model that can't be saved doesn't hold up the others. Opening it says why.
                continue
            }
        }
    }

    /// Opening a deleted model brings it back.
    func modelOpened(_ sha: String) {
        if let session { setDropped(sha, nil, account: session.accountID) }
        Task { await keepModels() }
    }

    func loadStorage() async -> LocalizedStringResource? {
        await listModels()
        guard let session, let api = try? API(session.endpoint.absoluteString) else { return "error.session" }
        do {
            let found = try await api.storage(token: session.token)
            if isOpen(session) { storage = found }
            return nil
        } catch {
            return Self.storageMessage(error)
        }
    }

    /// One project's copy, or every one without a project.
    func deleteFromServer(_ project: UUID? = nil) async -> LocalizedStringResource? {
        guard let session, let api = try? API(session.endpoint.absoluteString) else { return "error.session" }
        do {
            try await api.dropModels(project: project, token: session.token)
        } catch {
            return Self.storageMessage(error)
        }
        let failure = await loadStorage()
        await sync()
        return failure
    }

    func deleteFromPhone(_ shas: [String]) async {
        guard let account = session?.accountID else { return }
        for sha in shas { setDropped(sha, false, account: account) }
        if let loadedModel, shas.contains(loadedModel.sha) { self.loadedModel = nil }
        // The server hears first when it can. Until then it may drop its own copy to make room, counting on this one.
        if connected { await keepModels() }
        await ModelFiles.delete(shas, account: account)
        // Offline before: the server hears with the next sync.
        await keepModels()
    }

    private static func storageMessage(_ error: Error) -> LocalizedStringResource {
        switch error {
        case is URLError: "agent.offline"
        case PartRunError.unauthorized: "error.session"
        case PartRunError.rateLimited: "error.rateLimit"
        default: "error.connection"
        }
    }
}

/// Where the 3D models are, how much room they take, and a way to delete either copy.
struct StorageView: View {
    let model: AppModel
    @State private var failure: LocalizedStringResource?
    @State private var clearing: Place?

    enum Place { case server, phone }

    var body: some View {
        let models = model.storedModels
        Form {
            if let failure { ErrorLabel(message: failure).listRowBackground(Palette.surface) }
            if let storage = model.storage {
                Section {
                    VStack(alignment: .leading, spacing: Space.row) {
                        Text("storage.used \(size(storage.used)) \(size(storage.limit))").foregroundStyle(Palette.text)
                        ProgressView(value: min(1, Double(storage.used) / Double(max(1, storage.limit))))
                            .tint(Palette.action)
                            .accessibilityHidden(true)
                    }
                    Button("storage.clearServer", role: .destructive) { clearing = .server }
                        .dangerRow()
                        .disabled(storage.used == 0)
                        .confirmationDialog("storage.clearServer.title", isPresented: asking(.server), titleVisibility: .visible) {
                            Button("storage.clearServer", role: .destructive) { Task { failure = await model.deleteFromServer() } }
                        } message: {
                            if models.contains(where: { $0.onServer > 0 && $0.onPhone == 0 }) { Text("storage.clear.some") }
                            else { Text("storage.deleteServer.message") }
                        }
                } header: {
                    SectionText("storage.server")
                } footer: {
                    SectionText("storage.server.footer")
                }
                .listRowBackground(Palette.surface)
            }
            Section {
                Text(size(model.savedModels.values.reduce(0, +))).foregroundStyle(Palette.text)
                    .accessibilityIdentifier("storage.phoneSize")
                Button("storage.clearPhone", role: .destructive) { clearing = .phone }
                    .dangerRow()
                    .disabled(model.savedModels.isEmpty)
                    .confirmationDialog("storage.clearPhone.title", isPresented: asking(.phone), titleVisibility: .visible) {
                        Button("storage.clearPhone", role: .destructive) {
                            Task { await model.deleteFromPhone(Array(model.savedModels.keys)) }
                        }
                    } message: {
                        // Without the server's list, say the careful thing.
                        if model.storage == nil || models.contains(where: { $0.onPhone > 0 && $0.onServer == 0 }) { Text("storage.clear.some") }
                        else { Text("storage.deletePhone.message") }
                    }
            } header: {
                SectionText("storage.phone")
            } footer: {
                SectionText("storage.phone.footer")
            }
            .listRowBackground(Palette.surface)
            if !models.isEmpty {
                Section {
                    ForEach(models) { item in
                        StoredModelRow(model: model, item: item) { failure = $0 }
                    }
                } header: {
                    SectionText("storage.models")
                }
                .listRowBackground(Palette.surface)
            }
        }
        .screenBackground()
        .navigationTitle("storage.title")
        .navigationBarTitleDisplayMode(.inline)
        .task { failure = await model.loadStorage() }
        .refreshable { failure = await model.loadStorage() }
    }

    private func asking(_ place: Place) -> Binding<Bool> {
        Binding(get: { clearing == place }, set: { if !$0 { clearing = nil } })
    }
}

private func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

private struct StoredModelRow: View {
    let model: AppModel
    let item: StoredModel
    let report: (LocalizedStringResource?) -> Void
    @State private var deletingFromServer = false
    @State private var deletingFromPhone = false

    var body: some View {
        HStack(spacing: Space.row) {
            VStack(alignment: .leading, spacing: Space.tight) {
                Text(item.name).font(.headline).foregroundStyle(Palette.text)
                Group {
                    if item.onPhone == 0 { Text("storage.onlyServer \(size(item.onServer))") }
                    else if item.onServer == 0 { Text("storage.onlyPhone \(size(item.onPhone))") }
                    else { Text("storage.both \(size(item.onServer)) \(size(item.onPhone))") }
                }
                .font(.footnote)
                .foregroundStyle(Palette.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Menu {
                if item.onServer > 0 {
                    Button("storage.deleteServer", systemImage: "trash", role: .destructive) { deletingFromServer = true }
                }
                if item.onPhone > 0 {
                    Button("storage.deletePhone", systemImage: "iphone.slash", role: .destructive) { deletingFromPhone = true }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(Palette.action)
                    .frame(width: Space.touch, height: Space.touch)
                    .contentShape(.rect)
            }
            .accessibilityLabel(Text("storage.options \(item.name)"))
        }
        .confirmationDialog("storage.deleteServer.title \(item.name)", isPresented: $deletingFromServer, titleVisibility: .visible) {
            Button("storage.deleteServer", role: .destructive) { Task { report(await model.deleteFromServer(item.project)) } }
        } message: {
            if item.onPhone > 0 { Text("storage.deleteServer.message") } else { Text("storage.lastCopy") }
        }
        .confirmationDialog("storage.deletePhone.title \(item.name)", isPresented: $deletingFromPhone, titleVisibility: .visible) {
            Button("storage.deletePhone", role: .destructive) { Task { await model.deleteFromPhone([item.sha]) } }
        } message: {
            if item.onServer > 0 { Text("storage.deletePhone.message") } else { Text("storage.lastCopy") }
        }
    }
}
