import SwiftUI

struct WorkspaceView: View {
    private enum Screen { case run, projects, inventory, agent, settings }

    let model: AppModel
    @State private var screen = Screen.run
    /// A project page to show, asked for from another tab.
    @State private var opening: ProjectLink?

    var body: some View {
        tabs
            .task { await model.sync() }
            .onChange(of: model.openStop) { _, shop in if shop != nil { screen = .run } }
    }

    @ViewBuilder private var tabs: some View {
        let content = TabView(selection: $screen) {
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
        if #available(iOS 26, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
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
    @State private var showing: PartStatus?
    @State private var scope = RunScope.all
    @State private var query = ""
    @State private var showCovered = true
    @State private var path = NavigationPath()
    @AppStorage("seenRunHint") private var seenRunHint = false

    var body: some View {
        let itinerary = model.itinerary
        let search = query.trimmingCharacters(in: .whitespaces)
        let source = search.isEmpty ? model.parts : model.parts.filter { $0.matches(search) }
        let list = scope.list(source, itinerary: itinerary)
        NavigationStack(path: $path) {
            List {
                if search.isEmpty {
                    RunSummary(list: list, project: scope.title(itinerary), model: model)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    if scope == .all, let next = itinerary.next {
                        if next.toBuy.isEmpty, !next.covered.isEmpty {
                            StopCompleteCard(leg: next, nextLeg: itinerary.legs.first { $0.id != next.id && !$0.stop.visited }) {
                                _ = model.plan(model.runStops.map { stop in
                                    var stop = stop
                                    if stop.shopID == next.shop.id { stop.visited = true }
                                    return stop
                                })
                            }
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        } else {
                            NextStopSection(leg: next)
                        }
                    }
                }
                if let error = model.error {
                    ErrorLabel(message: error)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                if !list.toBuy.isEmpty {
                    Section {
                        ForEach(list.toBuy) { status in
                            RunRow(status: status, model: model, recording: $recording, showing: $showing, project: scope.project)
                        }
                    }
                    if list.bought == 0, !seenRunHint, search.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: Space.row) {
                            Text("run.hint")
                                .font(.footnote)
                                .foregroundStyle(Palette.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("run.hint.dismiss") { seenRunHint = true }
                                .buttonStyle(.row)
                                .font(.footnote.weight(.semibold))
                        }
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    }
                }
                if !list.covered.isEmpty {
                    Section {
                        if showCovered || list.toBuy.isEmpty {
                            ForEach(list.covered) { status in
                                RunRow(status: status, model: model, recording: $recording, showing: $showing, project: scope.project)
                            }
                        }
                    } header: {
                        HStack(spacing: Space.tight) {
                            Text("run.covered")
                            Text(verbatim: "· \(list.covered.count)")
                                .monospacedDigit()
                            Spacer()
                            if !list.toBuy.isEmpty {
                                Button {
                                    withAnimation(.snappy(duration: 0.25)) { showCovered.toggle() }
                                } label: {
                                    Image(systemName: showCovered ? "chevron.down" : "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .frame(width: Space.touch, height: Space.touch)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text("run.covered.toggle"))
                            }
                        }
                        .foregroundStyle(Palette.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .screenBackground()
            .overlay {
                if !search.isEmpty, list.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else if list.isEmpty, model.syncedAt == nil {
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
            .searchable(text: $query, prompt: "run.search")
            .refreshable { await model.sync() }
            .sheet(item: $recording) { PurchaseSheet(model: model, status: $0) }
            .fullScreenCover(item: $showing) { CounterCard(part: $0.part, quantity: $0.remaining) }
            .safeAreaInset(edge: .bottom) { UndoBar(model: model) }
        }
        .onChange(of: model.undoable) { _, new in
            if new != nil { seenRunHint = true }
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
    let model: AppModel
    @State private var showSync = false

    private var allDone: Bool { !list.isEmpty && list.toBuy.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            if !list.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: Space.row) {
                    VStack(alignment: .leading, spacing: Space.tight) {
                        if let project { Text(project).font(.headline).foregroundStyle(Palette.action) }
                        HStack(spacing: 8) {
                            if allDone {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.title)
                                    .foregroundStyle(Palette.done)
                                    .symbolEffect(.bounce, value: allDone)
                                    .accessibilityHidden(true)
                            }
                            // The headline carries this screen, so the bar title stays small.
                            if list.toBuy.isEmpty { Text("run.nothingLeft") }
                            else { Text("run.partsLeft \(list.toBuy.count)") }
                        }
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .foregroundStyle(Palette.text)
                        .contentTransition(.numericText())
                        .accessibilityAddTraits(.isHeader)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 6) {
                    ProgressCapsule(completed: list.bought, total: max(1, list.needed))
                        .accessibilityHidden(true)
                    HStack(alignment: .firstTextBaseline, spacing: Space.row) {
                        Text("run.pieces \(list.bought) \(list.needed)")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(Palette.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        SyncPill(model: model, showDetails: $showSync)
                    }
                }
                if list.unprinted > 0 {
                    Label("run.unprinted \(list.unprinted)", systemImage: "printer").labelStyle(.inline)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Palette.secondary)
                }
            } else {
                SyncLine(status: model.syncStatus, syncedAt: model.syncedAt, pending: model.unsentCount)
            }
        }
        .padding(.vertical, Space.tight)
        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
    }
}

/// Compact sync status pill on Run. Quiet when current; prominent when offline, paused or pending.
private struct SyncPill: View {
    let model: AppModel
    @Binding var showDetails: Bool

    private var needsAttention: Bool {
        model.unsentCount > 0 || model.syncStatus == .offline || model.syncStatus == .paused
    }

    private var statusAccessibilityValue: LocalizedStringResource {
        if model.unsentCount > 0 { return "sync.pending \(model.unsentCount)" }
        switch model.syncStatus {
        case .paused: return "sync.paused"
        case .offline: return "sync.offline"
        case .syncing: return "sync.syncing"
        case .current: return "run.sync.current"
        }
    }

    var body: some View {
        Button { showDetails.toggle() } label: {
            Group {
                if model.unsentCount > 0 {
                    Label("sync.pending \(model.unsentCount)", systemImage: "iphone")
                        .foregroundStyle(Palette.attention)
                } else {
                    switch model.syncStatus {
                    case .paused:
                        Label("sync.paused", systemImage: "pause.circle")
                            .foregroundStyle(Palette.secondary)
                    case .offline:
                        Label("sync.offline", systemImage: "wifi.slash")
                            .foregroundStyle(Palette.attention)
                    case .syncing:
                        Label("sync.syncing", systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(Palette.action)
                    case .current:
                        Image(systemName: "checkmark.icloud")
                            .foregroundStyle(Palette.secondary)
                    }
                }
            }
            .labelStyle(.inline)
            .font(.caption.weight(.medium))
            .padding(.horizontal, needsAttention ? 10 : 8)
            .padding(.vertical, 4)
            .background(needsAttention ? Palette.surface : Color.clear, in: .capsule)
        }
        .buttonStyle(.plain)
        .frame(minWidth: Space.touch, minHeight: Space.touch)
        .contentShape(.rect)
        .accessibilityLabel(Text("run.sync.details"))
        .accessibilityValue(Text(statusAccessibilityValue))
        .popover(isPresented: $showDetails) {
            VStack(alignment: .leading, spacing: Space.row) {
                SyncLine(status: model.syncStatus, syncedAt: model.syncedAt, pending: model.unsentCount)
                Button("sync.now") {
                    showDetails = false
                    Task { await model.sync() }
                }
                .buttonStyle(.secondary)
                .disabled(model.pauseSync || model.syncing)
            }
            .frame(minWidth: 220, alignment: .leading)
            .padding(Space.row)
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// Shown on Run when every item assigned to the current stop is covered, offering one-tap advance.
private struct StopCompleteCard: View {
    let leg: Itinerary.Leg
    let nextLeg: Itinerary.Leg?
    let markVisited: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            Label("run.stopDone \(leg.shop.name)", systemImage: "checkmark.circle.fill")
                .labelStyle(.inline)
                .font(.headline)
                .foregroundStyle(Palette.done)
            if let nextLeg {
                Text("run.stopDone.next \(nextLeg.shop.name)")
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
            }
            Button("stop.visited", action: markVisited)
                .buttonStyle(.primary)
        }
        .padding(Space.row)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.doneSoft, in: .rect(cornerRadius: Space.corner))
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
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
    var showing: Binding<PartStatus?>? = nil
    /// Set when Run shows one project, so stock offers are about that project's line.
    var project: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.row))
            : AnyLayout(HStackLayout(spacing: 14))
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
                                .labelStyle(.inline)
                                .font(.footnote).foregroundStyle(Palette.attention)
                        }
                    }
                }
                if let offer = status.stockOffer(project: project) {
                    StockLine(status: status, offer: offer, model: model)
                }
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(Palette.surface)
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
        .contextMenu {
            if status.remaining > 0 {
                Button {
                    model.record(part: status.part, quantity: min(status.remaining, Purchase.quantities.upperBound),
                                 lineIDs: status.purchaseLineIDs)
                } label: {
                    Label("run.gotAll \(status.remaining)", systemImage: "checkmark.circle")
                }
                if status.remaining > 1 {
                    Button {
                        model.record(part: status.part, quantity: 1, lineIDs: status.purchaseLineIDs)
                    } label: {
                        Label("run.gotOne", systemImage: "plus.circle")
                    }
                }
            }
            if let showing {
                Button { showing.wrappedValue = status } label: {
                    Label("counter.show", systemImage: "rectangle.portrait.on.rectangle.portrait")
                }
            }
            Button { UIPasteboard.general.string = status.part.code } label: {
                Label("run.copyCode", systemImage: "doc.on.doc")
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
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Palette.done)
                        .accessibilityHidden(true)
                    Text("undo.recorded \(purchase.quantity) \(part.code)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("undo.action") { model.undo(purchase.id) }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Palette.action)
                        .padding(.horizontal, 12)
                        .frame(minHeight: Space.touch)
                        .background(Palette.actionSoft, in: .capsule)
                }
                .padding(.leading, 16)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                .glassPill(interactive: false)
                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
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
