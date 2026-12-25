import SwiftUI

/// Marks reserved parts as built in, for a step or a whole project. Each part's stock page can put them back.
struct InstallSheet: View {
    let model: AppModel
    let label: String
    let fittings: [Fitting]
    /// Quantities as typed, by line. They start as suggested, once.
    @State private var typed: [Fitting.ID: String]
    @State private var failure: LocalizedStringResource?
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, label: String, fittings: [Fitting]) {
        self.model = model
        self.label = label
        self.fittings = fittings
        _typed = State(initialValue: Dictionary(fittings.map { ($0.id, String($0.suggested)) }, uniquingKeysWith: { a, _ in a }))
    }

    /// Nil while a quantity is more than the shelf holds. An empty field counts as none.
    private var commands: [LedgerCommand]? {
        var commands: [LedgerCommand] = []
        for fitting in fittings {
            let text = typed[fitting.id] ?? ""
            guard let quantity = text.isEmpty ? 0 : Int(text), (0...fitting.reserved).contains(quantity) else { return nil }
            if quantity > 0 { commands.append(fitting.command(quantity)) }
        }
        return commands
    }

    var body: some View {
        let commands = commands
        let none = commands?.isEmpty == true
        NavigationStack {
            Form {
                Section {
                    ForEach(fittings) { fitting in
                        FittingRow(fitting: fitting, quantity: Binding(
                            get: { typed[fitting.id] ?? "" }, set: { typed[fitting.id] = $0 }))
                    }
                    Button(none ? LocalizedStringKey("install.all") : "install.none") {
                        for fitting in fittings { typed[fitting.id] = none ? String(fitting.reserved) : "0" }
                    }
                } footer: {
                    SectionText("install.footer")
                }
                .listRowBackground(Palette.surface)
                if let failure { ErrorLabel(message: failure) }
            }
            .screenBackground()
            .navigationTitle("install.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("stock.confirm") {
                        failure = model.enqueue(commands ?? [], label: label)
                        if failure == nil { dismiss() }
                    }
                    .disabled(commands?.isEmpty != false)
                }
            }
        }
    }
}

private struct FittingRow: View {
    let fitting: Fitting
    @Binding var quantity: String

    var body: some View {
        HStack(spacing: Space.row) {
            VStack(alignment: .leading, spacing: Space.tight) {
                PartLabel(code: fitting.part.code, name: fitting.part.name)
                Text("install.reserved \(fitting.reserved)").font(.footnote).foregroundStyle(Palette.secondary)
            }
            TextField("bom.quantity", text: $quantity)
                .quantityPad()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(maxWidth: 80, minHeight: Space.touch)
                .accessibilityLabel(Text("install.quantity \(fitting.part.code)"))
                .accessibilityIdentifier("install-\(fitting.part.code)")
        }
    }
}

#if DEBUG
#Preview("Install parts") {
    let model = AppModel.buildPreview
    InstallSheet(model: model, label: "Companion Mini", fittings: model.projects[0].fittings)
}
#endif
