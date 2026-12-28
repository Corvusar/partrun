import SwiftUI

struct RunView: View {
    let model: AppModel
    let openProjects: () -> Void
    var openPrint: (String?) -> Void = { _ in }
    @State private var creatingProject = false
    @State private var addingPart: Project?
    @State private var assigning: Itinerary.Leg?
    @State private var recording: PartStatus?
    @State private var showing: PartStatus?
    @State private var stopFailure: LocalizedStringResource?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scope = RunScope.all
    @State private var query = ""
    @State private var showCovered = true
    @State private var showEmptySync = false
    @State private var path = NavigationPath()
    @AppStorage("seenRunHint") private var seenRunHint = false

    var body: some View {
        let itinerary = model.itinerary
        let search = query.trimmingCharacters(in: .whitespaces)
        let source = search.isEmpty ? model.parts : model.parts.filter { $0.matches(search) }
        let list = scope.list(source, itinerary: itinerary)
        let showsStop = search.isEmpty && scope == .all && itinerary.next != nil
        NavigationStack(path: $path) {
            List {
                if search.isEmpty, !list.isEmpty || showsStop {
                    RunSummary(list: list, project: scope.title(itinerary), model: model)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    if scope == .all, let next = itinerary.next {
                        if next.toBuy.isEmpty, !next.covered.isEmpty {
                            StopCompleteCard(leg: next, nextLeg: itinerary.legs.first { $0.id != next.id && !$0.stop.visited }) {
                                stopFailure = model.plan(model.runStops.map { stop in
                                    var stop = stop
                                    if stop.shopID == next.shop.id { stop.visited = true }
                                    return stop
                                })
                            }
                            .disabled(!model.canPlan)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            if let stopFailure { ErrorLabel(message: stopFailure) }
                        } else {
                            NextStopSection(leg: next)
                        }
                    }
                }
                if list.isEmpty, showsStop {
                    empty(list, search: search).listRowBackground(Color.clear)
                }
                if !list.isEmpty || showsStop, let error = model.error {
                    ErrorLabel(message: error)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                if !list.toBuy.isEmpty {
                    if !seenRunHint, search.isEmpty {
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
                    Section {
                        ForEach(list.toBuy) { status in
                            RunRow(status: status, model: model, recording: $recording, showing: $showing)
                        }
                    }
                }
                if !list.covered.isEmpty {
                    Section {
                        if showCovered || list.toBuy.isEmpty {
                            ForEach(list.covered) { status in
                                RunRow(status: status, model: model, recording: $recording, showing: $showing)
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
                                    withAnimation(reduceMotion ? nil : .snappy(duration: Motion.disclosure)) { showCovered.toggle() }
                                } label: {
                                    Image(systemName: showCovered ? "chevron.down" : "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .frame(width: Space.touch, height: Space.touch)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text("run.covered.toggle"))
                                .accessibilityValue(showCovered ? Text("run.expanded") : Text("run.collapsed"))
                            }
                        }
                        .foregroundStyle(Palette.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .screenBackground()
            .overlay {
                if list.isEmpty, !showsStop {
                    VStack {
                        SyncPill(model: model, showDetails: $showEmptySync)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, Space.page)
                        if model.syncedAt != nil, let error = model.error {
                            ErrorLabel(message: error).padding(.horizontal, Space.page)
                        }
                        empty(list, search: search)
                    }
                }
            }
            .sheet(isPresented: $creatingProject) { NewProjectSheet(model: model) }
            .sheet(item: $addingPart) { BOMEditor(model: model, project: $0) }
            .sheet(item: $assigning) { AssignPartsSheet(model: model, shopID: $0.id) }
            .navigationTitle("run.title")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Part.ID.self) { PartDetail(partID: $0, model: model) }
            .navigationDestination(for: RunPartRoute.self) {
                PartDetail(partID: $0.id, model: model, project: $0.project)
            }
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
            .fullScreenCover(item: $showing) { CounterCard(part: $0.part, quantity: $0.remaining, project: $0.project) }
            .safeAreaInset(edge: .bottom) { UndoBar(model: model) }
        }
        .onChange(of: itinerary.next?.id) { stopFailure = nil }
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

    @ViewBuilder private func empty(_ list: RunList, search: String) -> some View {
        if !search.isEmpty {
            ContentUnavailableView {
                Label("run.noMatches \(search)", systemImage: "magnifyingglass")
            } actions: {
                Button("run.clearSearch") { query = "" }.buttonStyle(.fittedSecondary)
            }
        } else if model.syncedAt == nil {
            ContentUnavailableView {
                Label("run.waiting", systemImage: "arrow.clockwise")
            } description: {
                if model.pauseSync { Text("sync.paused") }
                else { Text(model.error ?? "run.waiting.detail") }
            } actions: {
                Button("sync.now") { Task { await model.sync() } }
                    .buttonStyle(.fittedPrimary).disabled(model.syncing || model.pauseSync)
            }
        } else if case .stop(let id) = scope, let leg = model.itinerary.leg(id) {
            ContentUnavailableView {
                Label("run.emptyStop \(leg.shop.name)", systemImage: "mappin")
            } description: {
                Text("stop.assign.hint")
            } actions: {
                Button("stop.assign") { assigning = leg }.buttonStyle(.fittedPrimary).disabled(!model.canPlan)
            }
        } else if list.unprintedPieces > 0 {
            ContentUnavailableView {
                Label("run.printOnly", systemImage: "printer")
            } description: {
                Text("run.unprinted \(list.unprintedPieces)")
            } actions: {
                Button("run.openPrint") { openPrint(scope.project) }.buttonStyle(.fittedPrimary)
            }
        } else if let name = scope.project, let project = model.projects.first(where: { $0.name == name }) {
            ContentUnavailableView {
                Label("run.emptyProject \(name)", systemImage: "folder")
            } actions: {
                Button("bom.add") { addingPart = project }
                    .buttonStyle(.fittedPrimary)
                    .disabled(project.projectID == nil || model.pendingEdits.first?.rejected == true)
            }
        } else {
            ContentUnavailableView {
                Label("run.empty", systemImage: "checklist")
            } description: {
                Text(model.projects.isEmpty ? LocalizedStringKey("run.empty.detail") : "run.empty.existing")
            } actions: {
                if model.projects.isEmpty, model.state.workspace.projects != nil {
                    Button("bom.newProject") { creatingProject = true }
                        .buttonStyle(.fittedPrimary).disabled(model.pendingEdits.first?.rejected == true)
                } else {
                    Button("run.empty.action", action: openProjects).buttonStyle(.fittedPrimary)
                }
            }
        }
    }
}

private struct RunSummary: View {
    let list: RunList
    let project: String?
    let model: AppModel
    @State private var showSync = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                                    .symbolEffect(.bounce, value: allDone && !reduceMotion)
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
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.tight))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.row))
                    layout {
                        Text("run.pieces \(list.bought) \(list.needed)")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(Palette.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        SyncPill(model: model, showDetails: $showSync)
                    }
                }
                if list.unprintedPieces > 0 {
                    Label("run.unprinted \(list.unprintedPieces)", systemImage: "printer").labelStyle(.inline)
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

#if DEBUG
#Preview("Run") { RunView(model: .preview, openProjects: {}) }
#Preview("Offline, one saved here") { RunView(model: .offlinePreview, openProjects: {}) }
#Preview("New account") { RunView(model: AppModel(preview: OfflineState(syncedAt: .now)), openProjects: {}) }
#Preview("Covered") { RunView(model: .coveredPreview, openProjects: {}) }
#Preview("Accessibility size, dark") {
    RunView(model: .preview, openProjects: {}).dynamicTypeSize(.accessibility3).preferredColorScheme(.dark)
}
#endif
