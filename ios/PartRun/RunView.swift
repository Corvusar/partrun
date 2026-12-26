import SwiftUI

struct WorkspaceView: View {
    private enum Screen { case run, projects, inventory, agent, settings }

    let model: AppModel
    @State private var screen = Screen.run
    /// A project page to show, asked for from another tab.
    @State private var opening: ProjectLink?

    var body: some View {
        TabView(selection: $screen) {
            Tab("run.title", systemImage: "checklist", value: Screen.run) {
                RunView(model: model, openProjects: { screen = .projects }, openPrint: openPrint)
            }
            Tab("projects.title", systemImage: "folder", value: Screen.projects) {
                ProjectsView(model: model, opening: $opening)
            }
            Tab("inventory.title", systemImage: "shippingbox", value: Screen.inventory) { InventoryView(model: model) }
            Tab("agent.title", systemImage: "bubble.left.and.text.bubble.right", value: Screen.agent) {
                AgentView(model: model)
            }
            .badge(model.waitingOnEngineer)
            Tab("settings.title", systemImage: "gearshape", value: Screen.settings) { SettingsView(model: model) }
        }
        .task { await model.sync() }
        .onChange(of: model.openStop) { _, shop in if shop != nil { screen = .run } }
    }

    /// The Print page of the project Run shows, or of the only one with something to print. Otherwise the list, to pick one.
    private func openPrint(_ name: String?) {
        let waiting = model.projects.filter { $0.unprinted > 0 }
        let project = waiting.first { $0.name == name } ?? (waiting.count == 1 ? waiting[0] : nil)
        opening = project.map { ProjectLink(id: $0.id, page: .print) }
        screen = .projects
    }
}

struct RunView: View {
    let model: AppModel
    let openProjects: () -> Void
    var openPrint: (String?) -> Void = { _ in }
    @State private var recording: PartStatus?
    @State private var scope = RunScope.all
    @State private var path = NavigationPath()

    var body: some View {
        let itinerary = model.itinerary
        let list = scope.list(model.parts, itinerary: itinerary)
        NavigationStack(path: $path) {
            List {
                RunSummary(list: list, project: scope.title(itinerary), status: model.syncStatus,
                           syncedAt: model.syncedAt, pending: model.unsentCount)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                if scope == .all, let next = itinerary.next { NextStopSection(leg: next) }
                if let error = model.error {
                    ErrorLabel(message: error)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                if !list.toBuy.isEmpty {
                    ForEach(list.toBuy) { status in
                        RunRow(status: status, model: model, recording: $recording, project: scope.project)
                    }
                    if list.bought == 0 {
                        Text("run.hint")
                            .font(.footnote)
                            .foregroundStyle(Palette.secondary)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }
                if !list.covered.isEmpty {
                    Section {
                        ForEach(list.covered) { status in
                            RunRow(status: status, model: model, recording: $recording, project: scope.project)
                        }
                    } header: {
                        SectionText("run.covered")
                    }
                }
            }
            .listStyle(.plain)
            .screenBackground()
            .overlay {
                if list.isEmpty, model.syncedAt == nil {
                    ContentUnavailableView("run.waiting", systemImage: "arrow.clockwise",
                                           description: Text("run.waiting.detail"))
                } else if list.isEmpty, list.unprinted > 0 {
                    ContentUnavailableView {
                        Label("run.printOnly", systemImage: "printer")
                    } description: {
                        Text("run.unprinted \(list.unprinted)")
                    } actions: {
                        Button("run.openPrint") { openPrint(scope.project) }
                            .buttonStyle(.primary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                } else if list.isEmpty {
                    ContentUnavailableView {
                        Label("run.empty", systemImage: "checklist")
                    } description: {
                        Text("run.empty.detail")
                    } actions: {
                        Button("run.empty.action", action: openProjects)
                            .buttonStyle(.primary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .navigationTitle("run.title")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Part.ID.self) { PartDetail(partID: $0, model: model) }
            .navigationDestination(for: ExpeditionRoute.self) { route in
                switch route {
                case .expedition: ExpeditionView(model: model)
                case .stop(let shop): StopView(model: model, shopID: shop)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink(value: ExpeditionRoute.expedition) {
                        Label("expedition.title", systemImage: "map")
                    }
                }
                if model.projects.count > 1 || !itinerary.legs.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        ScopeFilter(projects: model.projects.count > 1 ? model.projects.map(\.name) : [],
                                    stops: itinerary.legs, selection: $scope)
                    }
                }
            }
            .refreshable { await model.sync() }
            .sheet(item: $recording) { PurchaseSheet(model: model, status: $0) }
            .safeAreaInset(edge: .bottom) { UndoBar(model: model) }
        }
        .onChange(of: model.projects.map(\.name)) { _, names in
            if case .project(let name) = scope, !names.contains(name) { scope = .all }
        }
        .onChange(of: model.openStop, initial: true) { _, shop in
            guard let shop else { return }
            // A tapped reminder opens its stop, or the run when the shop isn't a stop.
            path = NavigationPath()
            path.append(itinerary.leg(shop) == nil ? ExpeditionRoute.expedition : ExpeditionRoute.stop(shop))
            model.openStop = nil
        }
        .onChange(of: itinerary.legs.map(\.id)) { _, shops in
            if case .stop(let shop) = scope, !shops.contains(shop) { scope = .all }
        }
    }
}

/// Everything, one project, or one stop of the run.
enum RunScope: Hashable {
    case all, project(String), stop(UUID)

    func list(_ parts: [PartStatus], itinerary: Itinerary) -> RunList {
        switch self {
        case .all: return RunList(parts, project: nil)
        case .project(let name): return RunList(parts, project: name)
        case .stop(let shop):
            let here = Set(itinerary.leg(shop)?.stop.partIDs ?? [])
            return RunList(parts.filter { here.contains($0.id) }, project: nil)
        }
    }

    var project: String? {
        if case .project(let name) = self { name } else { nil }
    }

    func title(_ itinerary: Itinerary) -> String? {
        switch self {
        case .all: return nil
        case .project(let name): return name
        case .stop(let shop): return itinerary.leg(shop)?.shop.name
        }
    }
}

private struct ScopeFilter: View {
    let projects: [String]
    let stops: [Itinerary.Leg]
    @Binding var selection: RunScope

    var body: some View {
        Menu {
            Picker("run.scope", selection: $selection) {
                Text("run.scope.all").tag(RunScope.all)
                if !stops.isEmpty {
                    Section("run.scope.stops") {
                        ForEach(stops) { Text($0.shop.name).tag(RunScope.stop($0.shop.id)) }
                    }
                }
                if !projects.isEmpty {
                    Section("run.scope.projects") {
                        ForEach(projects, id: \.self) { Text($0).tag(RunScope.project($0)) }
                    }
                }
            }
        } label: {
            Label("run.scope", systemImage: selection == .all
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityValue(selection == .all ? Text("run.scope.all") : Text(verbatim: label))
    }

    private var label: String {
        switch selection {
        case .all: ""
        case .project(let name): name
        case .stop(let shop): stops.first { $0.shop.id == shop }?.shop.name ?? ""
        }
    }
}

private struct RunSummary: View {
    let list: RunList
    let project: String?
    let status: AppModel.SyncStatus
    let syncedAt: Date?
    let pending: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            if !list.isEmpty {
                VStack(alignment: .leading, spacing: Space.tight) {
                    if let project { Text(project).font(.headline).foregroundStyle(Palette.action) }
                    Group {
                        // The headline carries this screen, so the bar title stays small.
                        if list.toBuy.isEmpty { Text("run.nothingLeft") }
                        else { Text("run.partsLeft \(list.toBuy.count)") }
                    }
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .contentTransition(.numericText())
                    .accessibilityAddTraits(.isHeader)
                }
                ProgressView(value: Double(list.bought), total: Double(max(1, list.needed))) {
                    EmptyView()
                } currentValueLabel: {
                    Text("run.pieces \(list.bought) \(list.needed)")
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
                .tint(list.toBuy.isEmpty ? Palette.done : Palette.action)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("run.pieces \(list.bought) \(list.needed)"))
                if list.unprinted > 0 {
                    Label("run.unprinted \(list.unprinted)", systemImage: "printer").labelStyle(.inline)
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
            }
            SyncLine(status: status, syncedAt: syncedAt, pending: pending)
        }
        .padding(.bottom, Space.row)
    }
}

/// Quiet when everything is current, explicit when a purchase exists only on this iPhone.
struct SyncLine: View {
    let status: AppModel.SyncStatus
    let syncedAt: Date?
    let pending: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            if pending > 0 {
                Label("sync.pending \(pending)", systemImage: "iphone")
                    .foregroundStyle(Palette.attention)
            }
            switch status {
            case .paused: Label("sync.paused", systemImage: "pause.circle")
            case .offline: Label("sync.offline", systemImage: "wifi.slash")
            case .syncing: Label("sync.syncing", systemImage: "arrow.triangle.2.circlepath")
            case .current: EmptyView()
            }
            if let syncedAt, status != .syncing {
                // Yesterday's list must not look like this morning's.
                if Calendar.current.isDateInToday(syncedAt) {
                    Text("sync.updated \(syncedAt, format: .dateTime.hour().minute())")
                } else {
                    Text("sync.updated \(syncedAt, format: .dateTime.day().month().hour().minute())")
                }
            }
        }
        .labelStyle(.inline)
        .font(.footnote)
        .foregroundStyle(Palette.secondary)
        .accessibilityElement(children: .combine)
    }
}

struct RunRow: View {
    let status: PartStatus
    let model: AppModel
    @Binding var recording: PartStatus?
    /// Set when Run shows one project, so stock offers are about that project's line.
    var project: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.row))
            : AnyLayout(HStackLayout(spacing: 16))
        layout {
            Button { recording = status } label: {
                QuantityRing(remaining: status.remaining, progress: status.progress)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("purchase.record.part \(status.part.code)"))
            .accessibilityValue(Text("run.remaining \(status.remaining)"))
            .accessibilityIdentifier("record.\(status.id)")
            VStack(alignment: .leading, spacing: Space.tight) {
                NavigationLink(value: status.id) {
                    VStack(alignment: .leading, spacing: Space.tight) {
                        PartLabel(code: status.part.code, name: status.part.name, detail: status.projects)
                        if status.part.needsReview == true {
                            Label("parts.review", systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(Palette.attention)
                        }
                    }
                }
                if let offer = status.stockOffer(project: project) {
                    StockLine(status: status, offer: offer, model: model)
                }
            }
        }
        .padding(.vertical, 6)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if status.remaining > 0 {
                Button {
                    model.record(part: status.part, quantity: min(status.remaining, Purchase.quantities.upperBound),
                                 lineIDs: status.purchaseLineIDs)
                } label: {
                    Label("run.gotAll \(status.remaining)", systemImage: "checkmark")
                }
                .tint(Palette.done)
            }
        }
    }
}

private struct UndoBar: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack {
            if let purchase = model.undoable, let part = model.part(purchase.partID)?.part {
                HStack(spacing: Space.row) {
                    Text("undo.recorded \(purchase.quantity) \(part.code)")
                        .font(.subheadline)
                        .foregroundStyle(Palette.background)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("undo.action") { model.undo(purchase.id) }
                        .font(.headline)
                        .foregroundStyle(Palette.background)
                        .frame(minHeight: Space.touch)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, Space.tight)
                .background(Palette.text, in: .capsule)
                .padding(.horizontal, Space.page)
                .padding(.bottom, Space.row)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: model.undoable)
        .sensoryFeedback(.success, trigger: model.undoable) { _, new in new != nil }
        .onChange(of: model.undoable) { _, purchase in
            guard let purchase, let code = model.part(purchase.partID)?.part.code else { return }
            AccessibilityNotification.Announcement(
                String(localized: "undo.recorded \(purchase.quantity) \(code)")
            ).post()
        }
    }
}

#if DEBUG
#Preview("Run") { RunView(model: .preview, openProjects: {}) }
#Preview("Offline, one saved here") { RunView(model: .offlinePreview, openProjects: {}) }
#Preview("New account") { RunView(model: AppModel(preview: OfflineState(syncedAt: .now)), openProjects: {}) }
#Preview("Covered") { RunView(model: .coveredPreview, openProjects: {}) }
#Preview("Accessibility size, dark") {
    RunView(model: .preview, openProjects: {}).dynamicTypeSize(.accessibility3).preferredColorScheme(.dark)
}
#endif
