import SwiftUI

struct RunPartRoute: Hashable {
    let id: Part.ID
    let project: String?
}

struct PartDetail: View {
    let partID: Part.ID
    let model: AppModel
    var project: String? = nil
    @State private var recording: PartStatus?
    @State private var showing: PartStatus?
    @State private var asking: AgentTopic?
    @State private var choosingProject = false
    @ShowsPrices private var showsPrices

    var body: some View {
        // The part can leave the workspace while this screen is open.
        if let current = model.part(partID),
           project.map({ name in current.part.requirements.contains { $0.project == name } }) ?? true {
            let status = project.map { current.scoped(to: $0) } ?? current
            List {
                Section {
                    if let project {
                        Label(project, systemImage: "folder").foregroundStyle(Palette.action)
                    }
                    PartHero(status: status)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                // Its own section, so the card gets all four corners.
                Section {
                    if let details = status.part.metadata?.summary, !details.isEmpty {
                        Text(details).foregroundStyle(Palette.secondary)
                    }
                    if status.part.lots != nil {
                        NavigationLink {
                            StockView(model: model, partID: partID)
                        } label: {
                            LabeledContent {
                                if status.part.onHand > 0 {
                                    Text("onHand.counts \(status.part.onHand) \(status.part.freePieces)")
                                        .font(.subheadline)
                                        .foregroundStyle(Palette.secondary)
                                }
                            } label: {
                                Label("stock.title", systemImage: "shippingbox")
                            }
                        }
                        .accessibilityLabel(Text("stock.title"))
                        .accessibilityValue(status.part.onHand > 0
                                            ? Text("onHand.counts \(status.part.onHand) \(status.part.freePieces)")
                                            : Text(verbatim: ""))
                    }
                    if showsPrices, model.takesPrices { EstimateRow(model: model, part: status.part) }
                    if model.takesTags { TagsRow(model: model, part: status.part) }
                }
                .listRowBackground(Palette.surface)
                if !status.part.requirements.isEmpty { RequirementSection(requirements: status.part.requirements) }
                PurchaseSection(status: status, model: model)
            }
            .screenBackground()
            .navigationTitle(status.part.code)
            .navigationBarTitleDisplayMode(.inline)
            // The outer bar stays anchored while Undo appears above it.
            .safeAreaInset(edge: .bottom) { UndoBar(model: model) }
            .bottomActions {
                let printed = status.part.isPrinted
                let record = Button(printed ? LocalizedStringKey("purchase.printed.title") : "purchase.title") { recording = status }
                    .buttonStyle(.primary)
                let show = Button("counter.show") { showing = status }.buttonStyle(.secondary)
                // Side by side while the titles fit on one line, within thumb reach at a shop counter.
                if printed {
                    // No shop sells it, so there is nothing to show at a counter.
                    record
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Space.row) { show.fixedSize(horizontal: true, vertical: false); record }
                        VStack(spacing: Space.row) { record; show }
                    }
                }
            }
            .toolbar {
                let bound = boundProjects(status.part)
                if !bound.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            if bound.count == 1 { asking = AgentTopic(projectID: bound[0].id, partID: partID) }
                            else { choosingProject = true }
                        } label: {
                            Label("agent.ask", systemImage: "bubble.left.and.text.bubble.right")
                        }
                    }
                }
            }
            .confirmationDialog("agent.ask.project", isPresented: $choosingProject, titleVisibility: .visible) {
                ForEach(boundProjects(status.part), id: \.id) { project in
                    Button(project.name) { asking = AgentTopic(projectID: project.id, partID: partID) }
                }
            }
            .navigationDestination(item: $asking) { ConversationView(model: model, topic: $0) }
            .sheet(item: $recording) { PurchaseSheet(model: model, status: $0) }
            .fullScreenCover(item: $showing) { CounterCard(part: $0.part, quantity: $0.remaining, project: $0.project) }
        } else {
            ContentUnavailableView("parts.missing", systemImage: "questionmark.folder")
        }
    }

    /// The part's projects that have an agent thread.
    private func boundProjects(_ part: Part) -> [ProjectInfo] {
        var seen = Set<UUID>()
        return part.requirements.compactMap { line in
            guard let id = line.projectID, model.binding(for: id) != nil, seen.insert(id).inserted else { return nil }
            return ProjectInfo(id: id, name: line.project)
        }
    }
}

private struct PartHero: View {
    let status: PartStatus

    var body: some View {
        // A printed part on the printer isn't made yet.
        let left = status.part.isPrinted ? status.unprinted : status.remaining
        VStack(spacing: Space.row) {
            QuantityRing(remaining: left, progress: status.needed == 0 ? 1 : 1 - Double(left) / Double(status.needed),
                         large: true)
                .accessibilityHidden(true)
            Group {
                if status.part.requirements.isEmpty { Text("parts.unassigned") }
                else if left == 0 { Text("parts.covered") }
                else if left == status.printing { Text("build.printingCount \(left)") }
                else if status.part.isPrinted { Text("build.toPrint \(left)") }
                else { Text("run.remaining \(left)") }
            }
            .font(.headline)
            .foregroundStyle(left == 0 ? Palette.done : Palette.action)
            VStack(spacing: Space.tight) {
                Text(status.part.name).font(.title2.weight(.semibold)).foregroundStyle(Palette.text)
                if !status.part.spec.isEmpty {
                    Text(status.part.spec).font(.body).foregroundStyle(Palette.secondary).textSelection(.enabled)
                }
                CopyCodeButton(value: status.part.code)
                    .padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

private struct RequirementSection: View {
    let requirements: [Part.Requirement]

    var body: some View {
        Section(titled: "parts.requirements") {
            ForEach(requirements) { requirement in
                LabeledContent {
                    Text(requirement.quantity, format: .number).monospacedDigit().foregroundStyle(Palette.secondary)
                } label: {
                    Text(requirement.project)
                }
            }
        }
        .listRowBackground(Palette.surface)
    }
}

private struct PurchaseSection: View {
    let status: PartStatus
    let model: AppModel

    var body: some View {
        Section {
            if status.part.needsReview == true {
                Label("parts.review.detail", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Palette.attention)
            }
            if status.part.incoming > 0 {
                CountRow("parts.incoming", status.part.incoming)
            }
            CountRow("parts.purchased", status.part.purchased)
            if let installed = status.part.installed, installed > 0 {
                CountRow("stock.installed", installed)
            }
            ForEach(status.queued) { purchase in
                HStack {
                    Label("parts.queued \(purchase.quantity)", systemImage: "iphone")
                        .labelStyle(.inline)
                        .foregroundStyle(Palette.attention)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if model.canUndo(purchase), model.undoable?.id != purchase.id {
                        Button("undo.action") { model.undo(purchase.id) }
                            .buttonStyle(.row)
                            .accessibilityLabel(Text("undo.purchase \(purchase.quantity)"))
                    }
                }
            }
        } header: {
            SectionText(status.part.isPrinted ? LocalizedStringKey("build.state.printed") : "parts.purchases")
        } footer: {
            if status.part.needsReview != true, status.extra > 0 { SectionText("parts.extra \(status.extra)") }
        }
        .listRowBackground(Palette.surface)
    }
}

/// Held up to a shopkeeper across a noisy counter. Always light, so it stays readable in daylight.
struct CounterCard: View {
    let part: Part
    let quantity: Int
    var project: String? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: Space.page) {
                        if let project { Text(project).font(.headline).foregroundStyle(Palette.secondary) }
                        ViewThatFits(in: .horizontal) {
                            Text(part.code).font(FieldType.counterCode).fixedSize()
                            Text(part.code).font(FieldType.mediumCode).fixedSize()
                            Text(part.code).font(FieldType.wrappedCode).fixedSize()
                            // Break long identifiers evenly without changing the spoken code.
                            let split = part.code.index(part.code.startIndex, offsetBy: (part.code.count + 1) / 2)
                            Text(verbatim: "\(part.code[..<split])\n\(part.code[split...])")
                                .font(FieldType.wrappedCode).fixedSize()
                                .accessibilityLabel(Text(verbatim: part.code))
                            Text(part.code).font(FieldType.wrappedCode).fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(Palette.text)
                        if quantity > 0 {
                            Text("counter.quantity \(quantity)")
                                .font(FieldType.counterQuantity)
                                .minimumScaleFactor(0.5)
                                .foregroundStyle(Palette.action)
                        }
                        VStack(spacing: Space.row) {
                            Text(part.name).font(.largeTitle.weight(.semibold))
                            Text(part.spec).font(.title)
                        }
                        .foregroundStyle(Palette.text)
                    }
                    .multilineTextAlignment(.center)
                    .padding(Space.page)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(Palette.background)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .environment(\.colorScheme, .light)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

#if DEBUG
#Preview("Part") { NavigationStack { PartDetail(partID: "bearing", model: .offlinePreview) } }
#Preview("Show at counter") { CounterCard(part: .samples[0], quantity: 4) }
#endif
