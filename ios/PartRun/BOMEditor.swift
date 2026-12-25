import SwiftUI
import UniformTypeIdentifiers

private extension String {
    var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var optional: String? { clean.isEmpty ? nil : clean }
}

struct NewProjectSheet: View {
    let model: AppModel
    var renaming: Project?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let duplicate = model.projects.contains {
            $0.id != renaming?.id && $0.name.caseInsensitiveCompare(name.clean) == .orderedSame
        }
        NavigationStack {
            Form {
                Section {
                    TextField("bom.projectName", text: $name)
                    if duplicate { ErrorLabel(message: "bom.duplicate") }
                    if let failure { ErrorLabel(message: failure) }
                }
                .listRowBackground(Palette.surface)
            }
            .screenBackground()
            .navigationTitle(renaming == nil ? LocalizedStringKey("bom.newProject") : "projects.rename.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(renaming == nil ? LocalizedStringKey("bom.create") : "projects.rename.save") {
                        if let renaming { failure = model.rename(renaming, to: name.clean) }
                        else { failure = model.enqueue(.init(type: .project, name: name.clean), label: name.clean) }
                        if failure == nil { dismiss() }
                    }
                    .disabled(duplicate || !(1...100).contains(name.clean.unicodeScalars.count) || name.clean == renaming?.name)
                }
            }
        }
        .sheetHeight()
        .onAppear { if let renaming, name.isEmpty { name = renaming.name } }
    }
}

struct BOMEditor: View {
    let model: AppModel
    let project: Project
    let existing: Part.Requirement?
    let editingPart: Part?
    @State private var selected = ""
    @State private var draft = PartDraft()
    /// Both start at the saved line. The sheet owns them from then on.
    @State private var quantity: String
    @State private var reference: String
    @State private var failure: LocalizedStringResource?
    @State private var removing = false
    /// Free stock goes to a new line first, unless the engineer turns it off.
    @State private var reserve = true
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, project: Project, existing: Part.Requirement? = nil, editingPart: Part? = nil) {
        self.model = model
        self.project = project
        self.existing = existing
        self.editingPart = editingPart
        _quantity = State(initialValue: String(existing?.quantity ?? 1))
        _reference = State(initialValue: existing?.reference ?? "")
    }

    private var valid: Bool {
        guard let n = Int(quantity), (1...999999).contains(n), reference.clean.unicodeScalars.count <= 240 else { return false }
        return existing != nil || !selected.isEmpty || draft.valid
    }

    private func save(remove: Bool = false) {
        let count = remove ? "0" : String(Int(quantity) ?? 0)
        var command: LedgerCommand
        if let existing {
            command = LedgerCommand(type: .editLine, partID: editingPart?.id, lineID: existing.lineID, baseRevision: existing.revision,
                                    quantity: count, reference: reference.clean)
        } else {
            command = LedgerCommand(type: .addLine, projectID: project.projectID, quantity: count, reference: reference.clean)
            if selected.isEmpty {
                command.part = draft.part()
            } else {
                command.partID = selected
                if reserve, (model.part(selected)?.freeStock ?? 0) > 0 { command.useStock = true }
            }
        }
        let label = editingPart?.code ?? model.part(selected)?.part.code ?? draft.code.clean
        failure = model.enqueue(command, label: project.name + " · " + label)
        if failure == nil { dismiss() }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let editingPart {
                        Text(editingPart.code).font(.headline)
                    } else {
                        let used = Set(project.parts.map(\.id))
                        let choices = model.parts.filter { !used.contains($0.id) }
                        Picker("bom.part", selection: $selected) {
                            Text("bom.newPart").tag("")
                            // Parts already in stock come first, so nobody buys what's on the shelf.
                            let stocked = choices.filter { $0.freeStock > 0 }
                            if !stocked.isEmpty {
                                Section("bom.inStock") {
                                    ForEach(stocked) { status in
                                        Text("bom.partInStock \(status.part.code) \(status.part.name) \(status.freeStock)")
                                            .tag(status.id)
                                    }
                                }
                            }
                            Section("bom.otherParts") {
                                ForEach(choices.filter { $0.freeStock == 0 }) { status in
                                    Text(verbatim: status.part.code + " · " + status.part.name).tag(status.id)
                                }
                            }
                        }
                    }
                    LabeledContent("bom.quantity") {
                        TextField("bom.quantity", text: $quantity).quantityPad()
                            .multilineTextAlignment(.trailing).accessibilityIdentifier("bom.quantity")
                    }
                    TextField("bom.source", text: $reference, axis: .vertical)
                } header: { Text(project.name).foregroundStyle(Palette.secondary) }
                .listRowBackground(Palette.surface)
                if existing == nil, let free = model.part(selected)?.freeStock, free > 0 {
                    Section {
                        Toggle("bom.reserve", isOn: $reserve).accessibilityIdentifier("bom.reserve")
                    } footer: {
                        SectionText("bom.reserve.footer \(free)")
                    }
                    .listRowBackground(Palette.surface)
                }
                if selected.isEmpty && existing == nil {
                    Section(titled: "bom.newPart") {
                        NewPartFields(draft: $draft)
                    }
                    .listRowBackground(Palette.surface)
                }
                if existing != nil {
                    Button("bom.remove", role: .destructive) { removing = true }
                        .dangerRow()
                        .confirmationDialog("bom.removePrompt", isPresented: $removing, titleVisibility: .visible) {
                            Button("bom.remove", role: .destructive) { save(remove: true) }
                        }
                        .listRowBackground(Palette.surface)
                }
                if let failure { ErrorLabel(message: failure).listRowBackground(Palette.surface) }
            }
            .screenBackground()
            .navigationTitle(existing == nil ? Text("bom.add") : Text("bom.edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("bom.save") { save() }.disabled(!valid)
                }
            }
        }
    }
}

/// A new part as it's being typed.
struct PartDraft: Equatable {
    var name = ""
    var code = ""
    var spec = ""
    var category = "mechanical"
    var maker = ""
    var material = ""
    var dimensions = ""
    var package = ""
    var value = ""

    var electronic: Bool { category == "electronic" }
    var valid: Bool {
        !name.clean.isEmpty && !code.clean.isEmpty && spec.clean.unicodeScalars.count <= 240
            && [name, code, maker, material, dimensions, package, value].allSatisfy { $0.clean.unicodeScalars.count <= 100 }
    }

    func part(tags: [String] = []) -> NewPart {
        NewPart(name: name.clean, code: code.clean, spec: spec.clean, category: category,
                manufacturer: category == "printed" ? nil : maker.optional,
                material: electronic ? nil : material.optional, dimensions: electronic ? nil : dimensions.optional,
                package: electronic ? package.optional : nil, value: electronic ? value.optional : nil,
                tags: tags.isEmpty ? nil : tags)
    }
}

struct NewPartFields: View {
    @Binding var draft: PartDraft

    var body: some View {
        TextField("bom.code", text: $draft.code).autocorrectionDisabled()
        TextField("bom.name", text: $draft.name)
        Picker("bom.category", selection: $draft.category) {
            Text("bom.mechanical").tag("mechanical")
            Text("bom.electronic").tag("electronic")
            Text("inventory.kind.printed").tag("printed")
        }
        .pickerStyle(.segmented)
        // Nobody else made a part you print.
        if draft.category != "printed" { TextField("bom.maker", text: $draft.maker) }
        if draft.electronic {
            TextField("bom.package", text: $draft.package)
            TextField("bom.value", text: $draft.value)
        } else {
            TextField("bom.material", text: $draft.material)
            TextField("bom.dimensions", text: $draft.dimensions)
        }
        TextField("bom.spec", text: $draft.spec, axis: .vertical)
    }
}

struct BOMDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    let project: Project

    init(project: Project) { self.project = project }

    // `FileDocument` requires this. PartRun only exports.
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    // Built when the file is written, not each time the project screen redraws.
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(project.csv.utf8))
    }
}

#if DEBUG
#Preview("New project") { NewProjectSheet(model: .inventoryPreview) }
#Preview("Add a part") { BOMEditor(model: .inventoryPreview, project: AppModel.inventoryPreview.projects[0]) }
#Preview("Edit a line") {
    let part = AppModel.inventoryPreview.parts.first { $0.id == "bearing" }!.part
    BOMEditor(model: .inventoryPreview, project: AppModel.inventoryPreview.projects[0],
              existing: part.requirements[0], editingPart: part)
}
#endif
