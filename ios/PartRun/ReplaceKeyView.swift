import SwiftUI

/// Swaps the recovery key and ends every other way into the account. Nothing changes until the new key
/// has been entered back, so a key that was never really saved can't lock anyone out.
struct ReplaceKeySheet: View {
    private enum Step { case save, confirm, done }

    let model: AppModel
    @State private var path: [Step] = []
    @State private var current = ""
    @State private var new: String?
    @State private var copied = false
    @State private var entered = ""
    @State private var working = false
    @State private var error: LocalizedStringResource?
    /// The last answer was lost, so either key might be the one that works.
    @State private var unsure = false
    @State private var computers: [String] = []
    @State private var leaving = false
    @Environment(\.dismiss) private var dismiss

    private var finished: Bool { path.last == .done }

    var body: some View {
        NavigationStack(path: $path) {
            KeyStep(title: "recovery.replace") {
                VStack(alignment: .leading, spacing: 16) {
                    Text("recovery.replace.intro").foregroundStyle(Palette.text)
                    Effect("recovery.replace.key", systemImage: "key")
                    Effect("recovery.replace.phones", systemImage: "iphone")
                    Effect("recovery.replace.computers", systemImage: "desktopcomputer")
                    Effect("recovery.replace.data", systemImage: "checkmark.circle")
                }
                KeyField(title: "recovery.replace.current", key: $current)
            } actions: {
                if let error { ErrorLabel(message: error) }
                WorkingButton(title: "recovery.replace.start", working: working) { await start() }
                    .disabled(current.isEmpty || working)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() }.disabled(working) } }
            .navigationDestination(for: Step.self) { step in
                switch step {
                case .save: save
                case .confirm: confirm
                case .done: KeyReplaced(computers: computers) { dismiss() }
                }
            }
        }
        .onChange(of: current) { error = nil }
        .onChange(of: entered) {
            // Keep uncertain delivery visible until the server has resolved it.
            if !unsure { error = nil }
        }
        .interactiveDismissDisabled(working || (new != nil && !finished))
        .sensoryFeedback(.success, trigger: finished)
    }

    private var save: some View {
        KeyStep(title: "recovery.replace.save") {
            Text("recovery.replace.save.description").foregroundStyle(Palette.secondary)
            if let new { KeyDisplay(key: new) }
        } actions: {
            if let new { CopyKeyButton(key: new, copied: $copied).buttonStyle(.primary) }
            Button("recovery.saved") {
                error = nil
                path.append(.confirm)
            }
            .buttonStyle(.secondary)
        }
        // Going back would make another key and leave this saved one worthless.
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("common.cancel") { leaving = true }
                    .confirmationDialog(unsure ? LocalizedStringKey("recovery.replace.leave.unsure") : "recovery.replace.leave",
                                        isPresented: $leaving, titleVisibility: .visible) {
                        Button("recovery.replace.leave.action", role: .destructive) { dismiss() }
                        Button("recovery.replace.leave.stay", role: .cancel) {}
                    } message: {
                        if unsure { Text("recovery.replace.leave.unsure.message") } else { Text("recovery.replace.leave.message") }
                    }
            }
        }
    }

    private var confirm: some View {
        KeyStep(title: "recovery.replace.confirm") {
            Text("recovery.replace.confirm.description").foregroundStyle(Palette.secondary)
            KeyField(title: "recovery.replace.new", key: $entered)
        } actions: {
            if let error { ErrorLabel(message: error) }
            WorkingButton(title: "recovery.replace", working: working) { await finish() }
                .disabled(entered.isEmpty || working)
        }
        .navigationBarBackButtonHidden(working)
    }

    private func start() async {
        let key = trimmed(current)
        guard RecoveryKey.isValid(key) else {
            error = "recovery.replace.wrong"
            return
        }
        working = true
        error = nil
        switch await model.startKeyChange(current: key) {
        case .success(let value):
            new = value
            copied = false
            entered = ""
            path = [.save]
        case .failure(let failure):
            error = failure.message
        }
        working = false
    }

    private func finish() async {
        let key = trimmed(entered)
        guard key == new else {
            if key == trimmed(current) { error = "recovery.replace.old" } else { error = "recovery.replace.mismatch" }
            return
        }
        working = true
        error = nil
        switch await model.confirmKeyChange(key) {
        case .done(let names):
            computers = names
            path.append(.done)
        case .expired:
            new = nil
            unsure = false
            error = "recovery.replace.expired"
            path = []
        case .refused(let message):
            unsure = false
            error = message
        case .unsure(let message):
            unsure = true
            error = message
        }
        working = false
    }

    private func trimmed(_ key: String) -> String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// One step: what to read and fill in, with its action at the bottom.
private struct KeyStep<Content: View, Actions: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.page) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.page)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .bottomActions { actions }
    }
}

private struct Effect: View {
    let text: LocalizedStringKey
    let systemImage: String
    @ScaledMetric private var column: CGFloat = 28

    init(_ text: LocalizedStringKey, systemImage: String) {
        self.text = text
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.row) {
            Image(systemName: systemImage).foregroundStyle(Palette.action).frame(width: column).accessibilityHidden(true)
            Text(text).foregroundStyle(Palette.text)
        }
    }
}

private struct WorkingButton: View {
    let title: LocalizedStringKey
    let working: Bool
    let action: () async -> Void

    var body: some View {
        Button { Task { await action() } } label: {
            if working { ProgressView().tint(Palette.onAction).accessibilityLabel(Text("recovery.replace.working")) }
            else { Text(title) }
        }
        .buttonStyle(.primary)
    }
}

/// The new key works and nothing older does. What's left happens outside this iPhone.
private struct KeyReplaced: View {
    let computers: [String]
    let close: () -> Void

    var body: some View {
        KeyStep(title: "recovery.replace.done") {
            Label("recovery.replace.done.description", systemImage: "checkmark.circle.fill")
                .labelStyle(.inline)
                .font(.headline)
                .foregroundStyle(Palette.done)
            VStack(alignment: .leading, spacing: 16) {
                Effect("recovery.replace.done.delete", systemImage: "trash")
                Effect("recovery.replace.done.phones", systemImage: "iphone")
                if !computers.isEmpty { Effect("recovery.replace.done.computers", systemImage: "desktopcomputer") }
            }
            if !computers.isEmpty {
                Text(verbatim: computers.joined(separator: "\n"))
                    .font(.headline)
                    .foregroundStyle(Palette.text)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.surface, in: .rect(cornerRadius: Space.corner))
            }
        } actions: {
            Button("common.done", action: close).buttonStyle(.primary)
        }
        .navigationBarBackButtonHidden()
    }
}

#if DEBUG
#Preview("Replace the key") { ReplaceKeySheet(model: .offlinePreview) }
#Preview("Replaced") { NavigationStack { KeyReplaced(computers: ["Bench PC", "Workshop"]) {} } }
#endif
