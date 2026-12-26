import SwiftUI

/// Every computer that can reach this workspace, whether it may take messages, and a way to cut it off.
struct ComputersView: View {
    let model: AppModel
    @State private var connecting = false
    @State private var failure: LocalizedStringResource?

    var body: some View {
        Form {
            Section {
                Button("computers.connect") { connecting = true }
                if let failure { ErrorLabel(message: failure) }
            } footer: {
                SectionText("computers.footer")
            }
            .listRowBackground(Palette.surface)
            ForEach(model.computers) { computer in
                ComputerSection(model: model, computer: computer) { failure = $0 }
            }
        }
        .screenBackground()
        .navigationTitle("computers.title")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { InfoButton(message: "computers.footer") }
        }
        .task { failure = await model.loadComputers() }
        .refreshable { failure = await model.loadComputers() }
        .sheet(isPresented: $connecting) { ConnectSheet(model: model) }
    }
}

private struct ComputerSection: View {
    let model: AppModel
    let computer: Computer
    let report: (LocalizedStringResource?) -> Void
    @State private var disconnecting = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: Space.tight) {
                Text(computer.name).font(.headline).foregroundStyle(Palette.text)
                ComputerStatus(computer: computer)
                    .font(.footnote)
                    .foregroundStyle(Palette.secondary)
            }
            .accessibilityElement(children: .combine)
            if !computer.messagesOnly { MessagesSwitch(model: model, computer: computer, report: report) { Text("computers.messages") } }
            if computer.messages, !computer.online {
                Text("computers.relayOff").font(.footnote).foregroundStyle(Palette.secondary)
            }
            Button("computers.disconnect", role: .destructive) { disconnecting = true }
                .dangerRow()
                .accessibilityIdentifier("disconnect-\(computer.name)")
                .confirmationDialog("computers.disconnect.title \(computer.name)", isPresented: $disconnecting,
                                    titleVisibility: .visible) {
                    Button("computers.disconnect", role: .destructive) {
                        Task { report(await model.disconnect(computer)) }
                    }
                } message: {
                    Text("computers.disconnect.message")
                }
        }
        .listRowBackground(Palette.surface)
    }
}

struct ComputerStatus: View {
    let computer: Computer

    var body: some View {
        if computer.online {
            Label("computers.relayOn", systemImage: "circle.fill").labelStyle(.inline).foregroundStyle(Palette.done)
        } else if !computer.access, !computer.messagesOnly {
            Label("computers.expired", systemImage: "exclamationmark.triangle").labelStyle(.inline)
                .foregroundStyle(Palette.attention)
        } else if let seen = Conversation.date(computer.seen) {
            Text("computers.used \(seen.formatted(.relative(presentation: .named)))")
        } else {
            Text("computers.unused")
        }
    }
}

/// Messages can start work on the computer, so they are off until the engineer turns them on.
struct MessagesSwitch<Title: View>: View {
    let model: AppModel
    let computer: Computer
    let report: (LocalizedStringResource?) -> Void
    @ViewBuilder let title: Title
    /// What was just asked for, until the server has answered.
    @State private var asked: Bool?
    @State private var confirming = false

    private var bound: Bool {
        model.relayHosts.contains { $0.id == computer.hostID && !$0.bindings.isEmpty }
    }

    var body: some View {
        Toggle(isOn: Binding(get: { asked ?? computer.messages }, set: { on in
            if !on, bound { confirming = true } else { apply(on) }
        })) { title }
        .disabled(asked != nil)
        .accessibilityIdentifier("messages-\(computer.name)")
        .confirmationDialog("computers.messagesOff.title", isPresented: $confirming, titleVisibility: .visible) {
            Button("computers.messagesOff", role: .destructive) { apply(false) }
        } message: {
            Text("computers.messagesOff.message")
        }
    }

    private func apply(_ on: Bool) {
        asked = on
        Task {
            report(await model.setMessages(on, for: computer))
            asked = nil
        }
    }
}

/// A code that connects one computer. It stays open to say when that has happened, and offers messages then.
struct ConnectSheet: View {
    private struct PollKey: Equatable {
        let code: String?
        let active: Bool
    }

    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var code: API.ConnectCode?
    @State private var failure: LocalizedStringResource?
    @State private var copied = false
    /// When each computer's access ran out before the code was shown. A new or renewed one differs.
    @State private var before: [Computer.ID: String?] = [:]

    private var connected: Computer? {
        code == nil ? nil : model.computers.first { !$0.messagesOnly && before[$0.id] != .some($0.expires) }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let connected {
                    Section {
                        Label("computers.connected \(connected.name)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Palette.done)
                        MessagesSwitch(model: model, computer: connected, report: { failure = $0 }) { Text("computers.messages") }
                        if let failure { ErrorLabel(message: failure) }
                    } footer: {
                        SectionText("computers.messages.footer")
                    }
                    .listRowBackground(Palette.surface)
                } else if let code {
                    CodeSections(code: code, command: model.connectCommand(code.code), copied: $copied)
                } else if let failure {
                    Section {
                        ErrorLabel(message: failure)
                        Button("computers.retry") { Task { await load() } }
                    }
                    .listRowBackground(Palette.surface)
                } else {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
            }
            .sheetBackground()
            .navigationTitle("computers.connect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("common.done") { dismiss() } }
            }
            .task { await load() }
            // Watches for the computer while its code is on screen in the foreground.
            .task(id: PollKey(code: code?.code, active: scenePhase == .active)) {
                guard scenePhase == .active else { return }
                while code != nil, connected == nil, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled { _ = await model.loadComputers() }
                }
            }
        }
        .sheetHeight()
    }

    private func load() async {
        failure = await model.loadComputers()
        guard failure == nil else { return }
        before = Dictionary(uniqueKeysWithValues: model.computers.map { ($0.id, $0.expires) })
        switch await model.connectCode() {
        case .success(let value): code = value
        case .failure(let issue): failure = issue.message
        }
    }
}

private struct CodeSections: View {
    let code: API.ConnectCode
    let command: String
    @Binding var copied: Bool

    var body: some View {
        Section {
            Text(verbatim: code.code)
                .font(.system(.largeTitle, design: .monospaced, weight: .bold))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .textSelection(.enabled)
                .speechSpellsOutCharacters()
                .frame(maxWidth: .infinity)
                .padding(.vertical, Space.row)
                .accessibilityIdentifier("connectCode")
            if let expires = Conversation.date(code.expires) {
                Text("computers.code.expires \(expires.formatted(date: .omitted, time: .shortened))")
                    .foregroundStyle(Palette.secondary)
            }
        }
        .listRowBackground(Palette.surface)
        Section {
            Text(verbatim: command).font(.body.monospaced()).textSelection(.enabled)
            Button(copied ? LocalizedStringKey("computers.copied") : "computers.copy") {
                UIPasteboard.general.string = command
                copied = true
            }
        } header: {
            SectionText("computers.step")
        } footer: {
            SectionText("computers.step.footer")
        }
        .listRowBackground(Palette.surface)
    }
}

#if DEBUG
#Preview("Computers") { NavigationStack { ComputersView(model: .agentPreview) } }
#endif
