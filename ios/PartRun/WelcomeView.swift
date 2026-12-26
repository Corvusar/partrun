import SwiftUI

struct WelcomeView: View {
    let model: AppModel
    @AppStorage("lastServer") private var lastServer = API.hosted
    @State private var custom = false
    @State private var server = ""
    @State private var recovering = false
    @State private var restoredChoice = false

    private var endpoint: String { custom ? server : API.hosted }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                VStack(alignment: .leading, spacing: Space.row) {
                    Text(verbatim: "PartRun")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .foregroundStyle(Palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text("welcome.description").font(.title3).foregroundStyle(Palette.secondary)
                }
                TryCard()
                ServerChoice(custom: $custom, server: $server)
                if let error = model.error, !recovering { ErrorLabel(message: error) }
            }
            .padding(Space.page)
            .padding(.top, Space.section)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.background)
        .bottomActions {
            Button {
                Task { await model.open(server: endpoint, key: nil) }
            } label: {
                if model.busy { ProgressView().tint(Palette.onAction).accessibilityLabel(Text("welcome.connecting")) }
                else { Text("welcome.create") }
            }
            .buttonStyle(.primary)
            Button("welcome.restore") {
                model.clearError()
                recovering = true
            }
            .buttonStyle(.secondary)
        }
        .disabled(model.busy)
        .sheet(isPresented: $recovering) { RecoverySheet(model: model, server: endpoint) }
        .onAppear {
            guard !restoredChoice else { return }
            restoredChoice = true
            if lastServer != API.hosted {
                custom = true
                server = lastServer
            }
        }
    }
}

/// The app's one gesture, tried before an account exists. Nothing here is saved.
private struct TryCard: View {
    @State private var remaining = 4
    private let needed = 4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var done: Bool { remaining == 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Button {
                    remaining = remaining == 0 ? needed : remaining - 1
                } label: {
                    QuantityRing(remaining: remaining, progress: Double(needed - remaining) / Double(needed))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("welcome.try.action"))
                .accessibilityValue(Text("run.remaining \(remaining)"))
                PartLabel(code: "608-2RS", name: String(localized: "welcome.try.part"))
            }
            Group {
                if done {
                    Label("welcome.try.done", systemImage: "checkmark.circle.fill")
                        .labelStyle(.inline)
                        .foregroundStyle(Palette.done)
                } else {
                    Text("welcome.try.hint")
                        .foregroundStyle(Palette.secondary)
                }
            }
            .font(.footnote.weight(done ? .medium : .regular))
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(done ? Palette.doneSoft : Palette.surface, in: .rect(cornerRadius: 24))
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(done ? Palette.done.opacity(0.35) : .clear, lineWidth: 1.5)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: done)
        .sensoryFeedback(trigger: remaining) { _, new in new == 0 ? .success : .selection }
    }
}

private struct ServerChoice: View {
    @Binding var custom: Bool
    @Binding var server: String
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            Picker("welcome.server", selection: $custom) {
                Text("welcome.hosted").tag(false)
                Text("welcome.selfHosted").tag(true)
            }
            .pickerStyle(.segmented)
            if custom {
                TextField("welcome.url", text: $server, prompt: Text("welcome.url.placeholder"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.URL)
                    .submitLabel(.done)
                    .focused($editing)
                    .padding(16)
                    .background(Palette.surface, in: .rect(cornerRadius: Space.corner))
                Text("welcome.selfHosted.help").font(.footnote).foregroundStyle(Palette.secondary)
            }
        }
        .onChange(of: custom) { _, custom in
            if custom, server.isEmpty { editing = true }
        }
    }
}

#if DEBUG
#Preview("Welcome") { WelcomeView(model: AppModel(preview: OfflineState())) }
#endif
