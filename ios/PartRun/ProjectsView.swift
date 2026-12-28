import SwiftUI
import UniformTypeIdentifiers

enum ProjectPage: Hashable { case parts, print, assemble, model }

/// A project's page to open, such as from Run.
struct ProjectLink: Equatable {
    /// By `Project.id`, so an open project survives its rename.
    let id: Project.ID
    let page: ProjectPage
}

struct ProjectsView: View {
    let model: AppModel
    @Binding var opening: ProjectLink?
    @State private var creating = false
    @State private var query = ""
    @State private var renaming: Project?
    @State private var deleting: Project?
    @State private var selection: Route?
    /// The page each project was left on.
    @State private var pages: [Project.ID: ProjectPage] = [:]
    /// Counts what Run opened, so a page pushed earlier doesn't cover it.
    @State private var opened = 0
    @State private var columns = NavigationSplitViewVisibility.all
    @Environment(\.horizontalSizeClass) private var width

    private enum Route: Hashable {
        case project(Project.ID), part(Part.ID)
    }

    private var canCreate: Bool {
        model.state.workspace.projects != nil && model.state.edits?.first?.rejected != true
    }

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespaces)
        let matches = search.isEmpty ? [] : model.parts.filter { $0.matches(search) }
        // Beside the list there is always something to show. On its own, the list waits for a tap.
        let shown = selection ?? (width == .regular ? model.projects.first.map { .project($0.id) } : nil)
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $selection) {
                PendingChanges(model: model)
                if search.isEmpty {
                    ForEach(model.projects) { project in
                        NavigationLink(value: Route.project(project.id)) {
                            ProjectRow(project: project, printed: model.workshop(project.projectID)?.printed)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if model.canChange(project) {
                                Button("projects.delete") { deleting = project }.tint(.red)
                                Button("projects.rename") { renaming = project }.tint(Palette.action)
                            }
                        }
                        .listRowBackground(rowColor(.project(project.id), shown))
                    }
                } else {
                    ForEach(matches) { status in
                        NavigationLink(value: Route.part(status.id)) {
                            PartLabel(code: status.part.code, name: status.part.name, detail: status.projects)
                        }
                        .listRowBackground(rowColor(.part(status.id), shown))
                    }
                }
            }
            // As a sidebar this would lose the look the list has on its own.
            .listStyle(.insetGrouped)
            .screenBackground()
            .overlay {
                if !search.isEmpty, matches.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else if search.isEmpty, model.projects.isEmpty {
                    ContentUnavailableView {
                        Label("projects.empty", systemImage: "folder")
                    } description: {
                        Text("projects.empty.detail")
                    } actions: {
                        Button("bom.newProject") { creating = true }
                            .buttonStyle(.fittedPrimary)
                            .disabled(!canCreate)
                    }
                }
            }
            .navigationTitle("projects.title")
            .toolbar {
                Button { creating = true } label: { Label("bom.newProject", systemImage: "plus") }
                    .disabled(!canCreate)
            }
            .sheet(isPresented: $creating) { NewProjectSheet(model: model) }
            .projectEditing(model: model, renaming: $renaming, deleting: $deleting)
            .refreshable { await model.sync() }
            .searchable(text: $query, prompt: "projects.search")
            .toolbar(removing: .sidebarToggle)
        } detail: {
            NavigationStack {
                detail(shown)
                    .navigationDestination(for: Part.ID.self) { PartDetail(partID: $0, model: model) }
                    .navigationDestination(for: RunPartRoute.self) {
                        PartDetail(partID: $0.id, model: model, project: $0.project)
                    }
                    .buildDestinations(model)
            }
            // Another choice starts at its own first page.
            .id([AnyHashable(shown), AnyHashable(opened)])
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: opening, initial: true) { _, link in
            guard let link else { return }
            pages[link.id] = link.page
            selection = .project(link.id)
            opened += 1
            opening = nil
        }
        // Beside the list, a 3D model has too little room. Another page brings the list back.
        .onChange(of: showsModel(shown)) { _, alone in columns = alone ? .detailOnly : .all }
    }

    private func showsModel(_ route: Route?) -> Bool {
        guard case .project(let id) = route, pages[id] == .model else { return false }
        return model.workshop(model.projects.first { $0.id == id }?.projectID) != nil
    }

    private func rowColor(_ route: Route, _ shown: Route?) -> Color {
        width == .regular && route == shown ? Palette.actionSoft : Palette.surface
    }

    @ViewBuilder private func detail(_ route: Route?) -> some View {
        switch route {
        case .project(let id):
            if let project = model.projects.first(where: { $0.id == id }) {
                ProjectDetail(model: model, project: project,
                              chosen: Binding(get: { pages[id] ?? .parts }, set: { pages[id] = $0 })) { selection = nil }
            } else {
                // Deleted on another device while it was open here.
                ContentUnavailableView("projects.missing", systemImage: "questionmark.folder")
                    .background(Palette.background)
            }
        case .part(let id):
            PartDetail(partID: id, model: model)
        case nil:
            Palette.background.ignoresSafeArea()
        }
    }
}

private struct ProjectRow: View {
    let project: Project
    /// Nil on a server from before build plans.
    let printed: Workshop.Count?

    /// Counts BOM lines uniformly (bought and printed lines are disjoint).
    private var totalLines: Int { project.parts.count }
    private var doneLines: Int { max(0, totalLines - project.open - project.unprinted) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(project.name).font(.headline).foregroundStyle(Palette.text)
                Spacer(minLength: Space.tight)
                if !project.parts.isEmpty, project.open == 0, project.unprinted == 0 {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(Palette.done)
                        .accessibilityHidden(true)
                }
            }
            if totalLines > 0 {
                ProgressCapsule(completed: doneLines, total: totalLines, height: 6)
                    .accessibilityHidden(true)
            }
            if project.open > 0 {
                Text("projects.open \(project.open) \(project.bought)").font(.subheadline).foregroundStyle(Palette.secondary)
            }
            if project.unprinted > 0 {
                if let printed {
                    Label("build.printed \(printed.printed) \(printed.need)", systemImage: "printer").labelStyle(.inline)
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                } else {
                    Label("run.unprinted \(project.unprintedPieces)", systemImage: "printer").labelStyle(.inline)
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
            }
            if project.parts.isEmpty {
                Text("bom.empty").font(.subheadline).foregroundStyle(Palette.secondary)
            } else if project.open == 0, project.unprinted == 0 {
                Label("projects.covered", systemImage: "checkmark")
                    .labelStyle(.inline)
                    .font(.subheadline)
                    .foregroundStyle(Palette.done)
            }
        }
        .padding(.vertical, Space.tight)
    }
}

private struct ProjectDetail: View {
    let model: AppModel
    let project: Project
    /// The page this project was left on. It shows only while there is something to print or build.
    @Binding var chosen: ProjectPage
    let deleted: () -> Void
    @State private var failure: LocalizedStringResource?
    @ShowsPrices private var showsPrices
    @State private var adding = false
    @State private var editing: PartStatus?
    @State private var exporting = false
    @State private var exportFailed = false
    @State private var installing = false
    @State private var showingCost = false
    @State private var renaming: Project?
    @State private var deleting: Project?

    private struct Need: Identifiable {
        let status: PartStatus
        let line: Part.Requirement
        var id: Part.ID { status.id }
    }

    var body: some View {
        let shop = model.workshop(project.projectID)
        let page = shop == nil ? .parts : chosen
        Group {
            if let shop, page == .model {
                // The model needs the whole screen, and drags that a list would take for scrolling.
                VStack(spacing: Space.row) {
                    pages.padding(.horizontal, Space.page)
                    ModelViewer(model: model, shop: shop)
                }
                .background(Palette.background)
            } else {
                List {
                    if shop != nil {
                        pages
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    if let failure {
                        ErrorLabel(message: failure)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    if let shop, page == .print {
                        PrintQueue(model: model, shop: shop, failure: $failure)
                    } else if let shop, page == .assemble {
                        AssemblySteps(model: model, shop: shop, failure: $failure)
                    } else {
                        parts
                    }
                }
                .screenBackground()
                .refreshable { await model.sync() }
            }
        }
        .navigationTitle(project.name)
        // The model gets the room a large title takes.
        .navigationBarTitleDisplayMode(page == .model ? .inline : .automatic)
        .onChange(of: page) { failure = nil }
        .toolbar {
            Menu {
                if showsPrices, model.takesPrices, !project.parts.isEmpty {
                    Button { showingCost = true } label: { Label("cost.viewBreakdown", systemImage: "banknote") }
                }
                Button { exporting = true } label: { Label("bom.export", systemImage: "square.and.arrow.up") }
                    .disabled(project.parts.isEmpty)
                if !project.fittings.isEmpty {
                    Button { installing = true } label: { Label("install.action", systemImage: "wrench.and.screwdriver") }
                }
                if model.canChange(project) {
                    Button { renaming = project } label: { Label("projects.rename", systemImage: "pencil") }
                    Button(role: .destructive) { deleting = project } label: {
                        Label("projects.delete", systemImage: "trash")
                    }
                }
            } label: {
                Label("common.more", systemImage: "ellipsis.circle")
            }
        }
        .navigationDestination(isPresented: $showingCost) { CostView(model: model, projectID: project.id) }
        .projectEditing(model: model, renaming: $renaming, deleting: $deleting, deleted: deleted)
        .sheet(isPresented: $adding) { BOMEditor(model: model, project: project) }
        .sheet(isPresented: $installing) {
            InstallSheet(model: model, label: project.name, fittings: project.fittings)
        }
        .sheet(item: $editing) { status in
            BOMEditor(model: model, project: project,
                      existing: status.part.requirements.first { $0.project == project.name },
                      editingPart: status.part)
        }
        .fileExporter(isPresented: $exporting, document: BOMDocument(project: project),
                      contentType: .commaSeparatedText, defaultFilename: "PartRun-BOM") {
            if case .failure = $0 { exportFailed = true }
        }
    }

    private var pages: some View {
        Picker("build.page", selection: $chosen) {
            Text("project.parts").tag(ProjectPage.parts)
            Text("build.print").tag(ProjectPage.print)
            Text("build.assemble").tag(ProjectPage.assemble)
            Text("build.model").tag(ProjectPage.model)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("buildPage")
    }

    @ViewBuilder private var parts: some View {
        let needs = project.parts.compactMap { status in
            status.part.requirements.first { $0.project == project.name }.map { Need(status: status, line: $0) }
        }
        PendingChanges(model: model)
        if showsPrices, model.takesPrices {
            let cost = ProjectCost(project)
            // Only claim top-of-screen space once at least one part has a price or payment.
            if cost.priced > 0 {
                Section {
                    NavigationLink { CostView(model: model, projectID: project.id) } label: { CostRow(cost: cost) }
                }
                .listRowBackground(Palette.surface)
            }
        }
        Section(titled: "projects.needs") {
            ForEach(needs) { need in
                NeedRow(status: need.status, line: need.line) { editing = need.status }
            }
            Button { adding = true } label: { Label("bom.add", systemImage: "plus") }
                .disabled(project.projectID == nil || model.state.edits?.first?.rejected == true)
        }
        .listRowBackground(Palette.surface)
        if exportFailed { ErrorLabel(message: "bom.exportFailed") }
    }
}

/// The number is the control here too: on Run it records a purchase, in a project it edits what is needed.
private struct NeedRow: View {
    let status: PartStatus
    let line: Part.Requirement
    let edit: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.row))
            : AnyLayout(HStackLayout(spacing: 16))
        layout {
            Button(action: edit) {
                Text(line.quantity, format: .number)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(Palette.action)
                    .padding(.horizontal, Space.row)
                    .frame(minWidth: 52, minHeight: Space.touch)
                    .background(Palette.actionSoft, in: .rect(cornerRadius: Space.row))
            }
            .buttonStyle(.borderless)
            // Servers before revisions can't accept an edit.
            .disabled(line.revision == nil)
            .accessibilityLabel(Text("bom.editRevision \(line.revision ?? 1)"))
            .accessibilityValue(Text(line.quantity, format: .number))
            NavigationLink(value: RunPartRoute(id: status.id, project: line.project)) {
                PartLabel(code: status.part.code, name: status.part.name, detail: line.reference)
            }
        }
    }
}

/// Rename in a sheet; delete after an alert that says what is kept.
private struct ProjectEditing: ViewModifier {
    let model: AppModel
    @Binding var renaming: Project?
    @Binding var deleting: Project?
    var deleted: () -> Void = {}
    @State private var failure: LocalizedStringResource?

    func body(content: Content) -> some View {
        content
            .sheet(item: $renaming) { NewProjectSheet(model: model, renaming: $0) }
            .alert("projects.delete.title \(deleting?.name ?? "")", item: $deleting) { project in
                Button("common.cancel", role: .cancel) {}
                // Not styled destructive: the engineer chose Delete a moment ago.
                Button("projects.delete") {
                    failure = model.delete(project)
                    if failure == nil { deleted() }
                }
            } message: { _ in
                Text("projects.delete.message")
            }
            .alert("projects.delete.failed", item: $failure) { _ in
                Button("common.ok") {}
            } message: {
                Text($0)
            }
    }
}

private extension View {
    func projectEditing(model: AppModel, renaming: Binding<Project?>, deleting: Binding<Project?>,
                        deleted: @escaping () -> Void = {}) -> some View {
        modifier(ProjectEditing(model: model, renaming: renaming, deleting: deleting, deleted: deleted))
    }
}

extension AppModel {
    /// Only a project the server knows can be renamed or deleted, and not while a refused edit waits.
    func canChange(_ project: Project) -> Bool {
        project.projectID != nil && state.edits?.first?.rejected != true
            && state.workspace.projects?.contains { $0.id == project.projectID } == true
    }
}

struct PendingChanges: View {
    let model: AppModel

    var body: some View {
        if !model.refusedPurchases.isEmpty {
            Section {
                ForEach(model.refusedPurchases) { purchase in
                    VStack(alignment: .leading, spacing: Space.tight) {
                        Text("undo.recorded \(purchase.quantity) \(purchase.code ?? purchase.partID)").font(.headline)
                        RowActions {
                            Button("purchase.retry") { model.resolve(purchase, retry: true) }
                            Button("purchase.discard", role: .destructive) { model.resolve(purchase, retry: false) }
                        }
                    }
                }
            } header: {
                SectionText("purchase.refused.title")
            } footer: {
                SectionText("purchase.refused.detail")
            }
            .listRowBackground(Palette.surface)
        }
        PendingEdits(model: model)
    }
}

private struct PendingEdits: View {
    let model: AppModel
    @State private var newName = ""

    var body: some View {
        if let first = model.pendingEdits.first {
            Section {
                if first.rejected {
                    ErrorLabel(message: "ledger.conflict")
                    Text(first.command.name ?? first.label)
                    if first.command.type == .project || first.command.type == .renameProject {
                        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                        TextField("bom.projectName", text: $newName)
                        Button("ledger.rename") { model.resolveConflict(reapply: false, projectName: name) }
                            .disabled(!(1...100).contains(name.unicodeScalars.count) ||
                                      model.projects.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame })
                    }
                    if first.command.type == .editLine, let current = model.conflictLine {
                        LabeledContent("ledger.server", value: String(current.quantity) + " · " + (current.reference ?? ""))
                        LabeledContent("ledger.draft", value: (first.command.quantity ?? "") + " · " + (first.command.reference ?? ""))
                        Button("ledger.reapply") { model.resolveConflict(reapply: true) }
                    }
                    if !model.hasDependentLines {
                        Button("ledger.discard", role: .destructive) { model.resolveConflict(reapply: false) }
                    }
                } else {
                    Label("ledger.pending \(model.pendingEdits.count)", systemImage: "iphone")
                        .foregroundStyle(Palette.attention)
                }
            }
            // A list with a selection draws plain buttons as text.
            .buttonStyle(.row)
            .listRowBackground(Palette.surface)
        }
    }
}

#if DEBUG
#Preview("Projects") { ProjectsView(model: .inventoryPreview, opening: .constant(nil)) }
#Preview("New account") { ProjectsView(model: AppModel(preview: OfflineState(workspace: Workspace(projects: []), syncedAt: .now)), opening: .constant(nil)) }
#Preview("Project") {
    let model = AppModel.inventoryPreview
    NavigationStack { ProjectDetail(model: model, project: model.projects[0], chosen: .constant(.parts)) {} }
}
#Preview("A project to print") {
    @Previewable @State var page = ProjectPage.print
    let model = AppModel.buildPreview
    NavigationStack { ProjectDetail(model: model, project: model.projects[0], chosen: $page) {} }
}
#Preview("Refused by the server") {
    NavigationStack { List { PendingChanges(model: .refusedPreview) }.screenBackground() }
}
#endif
