import SwiftUI

/// Opens one project's conversation, optionally about a part.
struct AgentTopic: Hashable, Identifiable {
    let projectID: UUID
    var partID: Part.ID?

    var id: Self { self }
}

struct AgentView: View {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var connecting = false
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let threads = model.threads
        let computers = model.computers
        NavigationStack {
            List {
                if !model.proposals.isEmpty {
                    Section {
                        NavigationLink { ProposalList(model: model) } label: {
                            Label("agent.proposals \(model.proposals.count)", systemImage: "list.bullet.clipboard")
                        }
                    }
                    .listRowBackground(Palette.surface)
                }
                if !threads.isEmpty {
                    Section(titled: "agent.projects") {
                        ForEach(threads) { thread in
                            NavigationLink(value: AgentTopic(projectID: thread.binding.projectID)) {
                                ThreadRow(binding: thread.binding, host: thread.host,
                                          waiting: model.conversation(thread.binding.projectID).reduce(0) { $0 + $1.openRequests })
                            }
                        }
                    }
                    .listRowBackground(Palette.surface)
                }
                if !computers.isEmpty {
                    Section {
                        ForEach(computers) { computer in
                            if computer.messagesOnly {
                                ComputerLabel(computer: computer)
                            } else {
                                MessagesSwitch(model: model, computer: computer, report: { failure = $0 }) {
                                    ComputerLabel(computer: computer)
                                }
                            }
                        }
                        Button("computers.connect") { connecting = true }
                        if let failure { ErrorLabel(message: failure) }
                    } header: {
                        SectionText("agent.computers")
                    } footer: {
                        SectionText("agent.computers.footer")
                    }
                    .listRowBackground(Palette.surface)
                }
                if threads.isEmpty, computers.contains(where: \.messages) {
                    BindSteps(project: model.projects.count == 1 ? model.projects[0].name : nil)
                }
            }
            .screenBackground()
            .overlay {
                if threads.isEmpty, computers.isEmpty, model.proposals.isEmpty { empty }
            }
            .navigationTitle("agent.title")
            // Coming back from the computer is when a new one is most likely to be there.
            .task(id: scenePhase) { if scenePhase == .active { await load() } }
            .refreshable {
                await model.sync()
                await load()
            }
            .navigationDestination(for: AgentTopic.self) { ConversationView(model: model, topic: $0) }
            .sheet(isPresented: $connecting) { ConnectSheet(model: model) }
        }
    }

    /// Asks for a computer only once the server has said there is none.
    @ViewBuilder private var empty: some View {
        if model.relay.computers != nil {
            ContentUnavailableView {
                Label("agent.empty", systemImage: "desktopcomputer")
            } description: {
                Text("agent.empty.detail")
            } actions: {
                Button("computers.connect") { connecting = true }
                    .buttonStyle(.primary)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } else if let failure {
            ContentUnavailableView {
                Label("agent.computers.unknown", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
            } description: {
                Text(failure)
            } actions: {
                Button("computers.retry") { Task { await load() } }
            }
        } else {
            ProgressView()
        }
    }

    private func load() async {
        let issue = await model.loadComputers()
        // Leaving the tab cancels the request, which isn't a failure to report.
        if !Task.isCancelled { failure = issue }
    }
}

private struct ComputerLabel: View {
    let computer: Computer

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(computer.name).foregroundStyle(Palette.text)
            ComputerStatus(computer: computer).font(.footnote).foregroundStyle(Palette.secondary)
        }
    }
}

/// Messages are on, but no project has a thread yet. That part happens on the computer.
private struct BindSteps: View {
    /// Named in the command when there is only one it could be.
    let project: String?

    private var commands: String {
        // Quoted for a shell, since the name is typed by a person.
        let name = (project ?? "PROJECT").replacingOccurrences(of: "'", with: "'\\''")
        return "partrun bridge allow\npartrun bridge bind '\(name)'\npartrun bridge run"
    }

    var body: some View {
        Section {
            Text(verbatim: commands).font(.callout.monospaced()).textSelection(.enabled)
        } header: {
            SectionText("agent.bind")
        } footer: {
            SectionText("agent.bind.footer")
        }
        .listRowBackground(Palette.surface)
    }
}

private struct ThreadRow: View {
    let binding: ThreadBinding
    let host: Workstation
    let waiting: Int

    var body: some View {
        HStack(spacing: Space.row) {
            VStack(alignment: .leading, spacing: Space.tight) {
                Text(binding.project).font(.headline).foregroundStyle(Palette.text)
                Text(binding.label).font(.subheadline).foregroundStyle(Palette.secondary).lineLimit(2)
                HostStatus(host: host).font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if waiting > 0 {
                Text(waiting, format: .number)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.onAction)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(Palette.action, in: .capsule)
                    .accessibilityLabel(Text("agent.waiting \(waiting)"))
            }
        }
        .padding(.vertical, Space.tight)
    }
}

/// Online, or when the computer was last heard from.
struct HostStatus: View {
    let host: Workstation

    var body: some View {
        if host.online {
            Label("workstation.online", systemImage: "circle.fill")
                .labelStyle(.inline)
                .foregroundStyle(Palette.done)
        } else if let seen = Conversation.date(host.seen) {
            Label("workstation.seen \(seen.formatted(.relative(presentation: .named)))", systemImage: "circle")
                .labelStyle(.inline)
                .foregroundStyle(Palette.secondary)
        } else {
            Label("workstation.offline", systemImage: "circle")
                .labelStyle(.inline)
                .foregroundStyle(Palette.secondary)
        }
    }
}

private struct ProposalList: View {
    let model: AppModel
    @State private var confirming: String?
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let groups = Dictionary(grouping: model.proposals, by: \.project)
        let projects = groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.row) {
                ForEach(projects, id: \.self) { project in
                    let waiting = groups[project] ?? []
                    Section {
                        ForEach(waiting) { ProposalCard(model: model, proposal: $0) }
                    } header: {
                        ProposalHeader(project: project, ready: waiting.count { !$0.stale }) { confirming = project }
                    }
                }
            }
            .padding(Space.page)
        }
        .background(Palette.background)
        .overlay {
            if model.proposals.isEmpty {
                ContentUnavailableView("agent.proposals.none", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle("agent.proposals.title")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(Text("agent.proposals.applyAll.title \(confirming ?? "")"), item: $confirming,
                            titleVisibility: .visible) { project in
            let ready = model.proposals.filter { $0.project == project && !$0.stale }
            Button("agent.proposals.applyAll \(ready.count)") {
                failure = model.enqueue(ready.map { LedgerCommand(type: .approve, proposalID: $0.id) }, label: project)
            }
        } message: { _ in
            Text("agent.proposals.applyAll.message")
        }
        .safeAreaInset(edge: .bottom) {
            if let failure { ErrorLabel(message: failure).padding(Space.page) }
        }
    }
}

private struct ProposalHeader: View {
    let project: String
    let ready: Int
    let applyAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            Text(project).font(.headline).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            if ready > 1 {
                Button("agent.proposals.applyAll \(ready)", action: applyAll)
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("applyAll")
            }
        }
        .padding(.top, Space.row)
    }
}

/// A change an agent proposed to a BOM. It changes nothing until the engineer applies it.
struct ProposalCard: View {
    let model: AppModel
    let proposal: Proposal
    @State private var failure: LocalizedStringResource?
    @ShowsPrices private var showsPrices

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            Label { Text(title) } icon: { Image(systemName: "list.bullet.clipboard") }
                .labelStyle(.inline)
                .font(.headline)
                .foregroundStyle(Palette.text)
            Text(proposal.name).font(.subheadline).foregroundStyle(Palette.secondary)
            HStack(spacing: Space.row) {
                Text(proposal.current, format: .number).foregroundStyle(Palette.secondary)
                Image(systemName: "arrow.right").foregroundStyle(Palette.secondary)
                Text(proposal.quantity, format: .number).foregroundStyle(Palette.text)
                let delta = proposal.quantity - proposal.current
                if delta != 0 {
                    Text(verbatim: delta > 0 ? "+\(delta)" : "\(delta)")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(delta > 0 ? Palette.action : Palette.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(delta > 0 ? Palette.actionSoft : Palette.background, in: .capsule)
                }
            }
            .font(.system(.title3, design: .rounded, weight: .bold))
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("agent.proposal.quantity \(proposal.current) \(proposal.quantity)"))
            if showsPrices, let price = proposal.price, let value = price.value {
                Text("price.about \(Money.format(value, price.currency))").font(.subheadline).foregroundStyle(Palette.text)
            }
            if let reference = proposal.reference, !reference.isEmpty {
                Text(reference).font(.footnote).foregroundStyle(Palette.secondary)
            }
            if let author = proposal.author, !author.isEmpty {
                Text("agent.proposal.by \(author)").font(.footnote).foregroundStyle(Palette.secondary)
            }
            if proposal.fromStock > 0 && !proposal.stale {
                Label {
                    Text("agent.proposal.fromStock \(proposal.fromStock)")
                } icon: {
                    Image(systemName: "shippingbox")
                }
                .font(.footnote).foregroundStyle(Palette.done)
            }
            if proposal.stale { ErrorLabel(message: "agent.proposal.stale") }
            if let failure { ErrorLabel(message: failure) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.row) { keep; apply }
                VStack(spacing: Space.row) { apply; keep }
            }
        }
        .padding(Space.page)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: .rect(cornerRadius: Space.corner))
    }

    private var title: LocalizedStringResource {
        switch proposal.action {
        case "add": "agent.proposal.add \(proposal.code)"
        case "swap": "agent.proposal.swap \(proposal.replaces ?? "") \(proposal.code)"
        case "remove": "agent.proposal.remove \(proposal.code)"
        default: "agent.proposal.change \(proposal.code)"
        }
    }

    private var apply: some View {
        Button("agent.proposal.apply") { failure = model.approve(proposal) }
            .buttonStyle(.primary)
            .disabled(proposal.stale)
    }

    private var keep: some View {
        Button("agent.proposal.keep") { failure = model.reject(proposal) }.buttonStyle(.secondary)
    }
}

#if DEBUG
#Preview("Agent") { AgentView(model: .agentPreview) }
#Preview("No computer") { AgentView(model: .inventoryPreview) }
#Preview("Proposal") {
    ProposalCard(model: .agentPreview, proposal: AppModel.agentPreview.proposals[0]).padding().background(Palette.background)
}
#endif
