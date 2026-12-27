import SwiftUI

/// What the server accepts as tags, and how several are typed into one field.
enum TagText {
    static let limit = 20

    static func split(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { ",;\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func valid(_ tags: [String]) -> Bool {
        tags.count <= limit && tags.allSatisfy { $0.unicodeScalars.count <= 40 }
    }
}

struct TagsRow: View {
    let model: AppModel
    let part: Part
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            LabeledContent {
                HStack(spacing: 6) {
                    if part.tagNames.isEmpty {
                        Text("tags.add")
                            .foregroundStyle(Palette.action)
                    } else {
                        Text(verbatim: part.tagNames.joined(separator: ", "))
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.secondary)
                        .accessibilityHidden(true)
                }
            } label: {
                Label("inventory.tags", systemImage: "tag")
                    .foregroundStyle(Palette.text)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("editTags")
        .sheet(isPresented: $editing) { TagEditor(model: model, part: part) }
    }
}

private struct TagEditor: View {
    let model: AppModel
    let part: Part
    /// Starts at the saved tags. The sheet owns them from then on.
    @State private var tags: [String]
    @State private var typed = ""
    @State private var failure: LocalizedStringResource?
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, part: Part) {
        self.model = model
        self.part = part
        _tags = State(initialValue: part.tagNames)
    }

    var body: some View {
        // Typed but not added yet still counts, so Save never drops it.
        let wanted = merged
        let others = model.tags.filter { !has(wanted, $0) }
        NavigationStack {
            Form {
                Section {
                    ForEach(tags, id: \.self) { tag in
                        HStack {
                            Text(verbatim: tag)
                            Spacer()
                            Button { tags.removeAll { $0 == tag } } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(Palette.secondary)
                                    .frame(width: Space.touch, height: Space.touch)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(Text("tags.remove \(tag)"))
                        }
                    }
                    TextField("tags.new", text: $typed)
                        .autocorrectionDisabled()
                        .onSubmit { tags = merged; typed = "" }
                        .accessibilityIdentifier("tags.new")
                    if !TagText.valid(wanted) { ErrorLabel(message: "tags.invalid") }
                    if let failure { ErrorLabel(message: failure) }
                } header: {
                    Text(part.code).foregroundStyle(Palette.secondary)
                } footer: {
                    SectionText("tags.help")
                }
                .listRowBackground(Palette.surface)
                if !others.isEmpty {
                    Section(titled: "tags.used") {
                        ForEach(others, id: \.self) { tag in
                            Button { tags.append(tag) } label: {
                                Label { Text(verbatim: tag) } icon: { Image(systemName: "plus") }
                            }
                        }
                    }
                    .listRowBackground(Palette.surface)
                }
            }
            .sheetBackground()
            .navigationTitle("inventory.tags")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("bom.save") { save(wanted) }.disabled(!TagText.valid(wanted))
                }
            }
        }
        .sheetHeight()
    }

    private var merged: [String] { tags + TagText.split(typed).filter { !has(tags, $0) } }

    private func has(_ list: [String], _ tag: String) -> Bool {
        list.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
    }

    private func save(_ wanted: [String]) {
        // Only what changed here, so a tag an agent added meanwhile stays.
        let add = wanted.filter { !has(part.tagNames, $0) }, remove = part.tagNames.filter { !has(wanted, $0) }
        if !add.isEmpty || !remove.isEmpty {
            failure = model.enqueue(LedgerCommand(type: .tagPart, partID: part.id, add: add, remove: remove), label: part.code)
        }
        if failure == nil { dismiss() }
    }
}

#if DEBUG
#Preview("Tags") { TagEditor(model: .inventoryPreview, part: AppModel.inventoryPreview.parts[0].part) }
#endif
