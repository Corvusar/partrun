import SwiftUI

/// Whether this iPhone shows amounts at all. Off hides every price and stops the app from asking for one.
@propertyWrapper struct ShowsPrices: DynamicProperty {
    @AppStorage(Money.showKey) private var on = true

    init() {}

    var wrappedValue: Bool { on }
}

extension AppModel {
    /// A server from before prices or tags refuses them, so the app doesn't offer them.
    var takesPrices: Bool { features.contains("prices") }
    var takesTags: Bool { features.contains("tags") }
}

/// An amount as it's being typed. Nothing typed means nobody said, which is always fine.
struct AmountDraft: Equatable {
    var text: String
    var currency: String

    init(_ amount: String? = nil, currency: String? = nil) {
        text = (amount ?? "").replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
        self.currency = currency ?? UserDefaults.standard.string(forKey: Money.currencyKey) ?? Money.localCurrency
    }

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }
    var value: String? { Money.plain(text) }
    var valid: Bool { isEmpty || value != nil }
}

/// An amount and its currency, on one line while there is room.
struct AmountField: View {
    let title: LocalizedStringKey
    @Binding var draft: AmountDraft
    let used: [String]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.tight))
            : AnyLayout(HStackLayout(spacing: Space.row))
        VStack(alignment: .leading, spacing: Space.tight) {
            layout {
                Text(title).foregroundStyle(Palette.text).accessibilityHidden(true)
                HStack(spacing: Space.row) {
                    TextField(title, text: $draft.text, prompt: Text("price.optional").foregroundStyle(Palette.secondary))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                        .frame(minHeight: Space.touch)
                        .accessibilityIdentifier("price.amount")
                    CurrencyMenu(selection: $draft.currency, used: used)
                }
            }
            if !draft.valid { ErrorLabel(message: "price.invalid") }
        }
    }
}

private enum CurrencyCatalog {
    static let names: [String: String] = {
        var map: [String: String] = [:]
        for code in Locale.commonISOCurrencyCodes {
            map[code] = [code, Locale.current.localizedString(forCurrencyCode: code)].compactMap { $0 }.joined(separator: " · ")
        }
        return map
    }()

    static func name(_ code: String) -> String {
        names[code] ?? [code, Locale.current.localizedString(forCurrencyCode: code)].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Shows the code alone, and the names in the menu. The ones in use come first.
struct CurrencyMenu: View {
    @Binding var selection: String
    let used: [String]

    var body: some View {
        let first = used + [selection, Money.localCurrency, "EUR", "USD"].filter { !used.contains($0) }
        let top = first.enumerated().filter { first.firstIndex(of: $0.element) == $0.offset }.map(\.element)
        Menu {
            Picker("price.currency", selection: $selection) {
                Section { ForEach(top, id: \.self) { Text(verbatim: CurrencyCatalog.name($0)).tag($0) } }
                Section {
                    ForEach(Locale.commonISOCurrencyCodes.filter { !top.contains($0) }, id: \.self) {
                        Text(verbatim: CurrencyCatalog.name($0)).tag($0)
                    }
                }
            }
        } label: {
            HStack(spacing: Space.tight) {
                Text(verbatim: selection)
                Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
            }
            .foregroundStyle(Palette.action)
            .frame(minWidth: Space.touch, minHeight: Space.touch)
            .contentShape(.rect)
        }
        .accessibilityLabel(Text("price.currency"))
        .accessibilityValue(Text(verbatim: CurrencyCatalog.name(selection)))
        .accessibilityIdentifier("price.currency")
    }
}

/// A part's estimate: single tappable row that opens the editor, with optional source link.
struct EstimateRow: View {
    let model: AppModel
    let part: Part
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Button { editing = true } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        if let price = part.price, let value = price.value {
                            Text("price.each \(Money.format(value, price.currency))")
                                .foregroundStyle(Palette.text)
                        } else {
                            Text("price.add")
                                .foregroundStyle(Palette.action)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.secondary)
                            .accessibilityHidden(true)
                    }
                } label: {
                    Label("price.estimate", systemImage: "banknote")
                        .foregroundStyle(Palette.text)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("editPrice")
            if let price = part.price {
                HStack(spacing: Space.row) {
                    if let date = price.date {
                        let day = date.formatted(date: .abbreviated, time: .omitted)
                        if price.stale() {
                            Label("price.stale \(day)", systemImage: "clock").labelStyle(.inline)
                                .font(.footnote).foregroundStyle(Palette.attention)
                        } else if let author = price.by {
                            Text("price.checkedBy \(author) \(day)").font(.footnote).foregroundStyle(Palette.secondary)
                        } else {
                            Text("price.checked \(day)").font(.footnote).foregroundStyle(Palette.secondary)
                        }
                    }
                    if let link = price.link {
                        Link(destination: link) {
                            Text("price.open")
                                .font(.footnote.weight(.semibold))
                                .frame(minHeight: Space.touch)
                                .contentShape(.rect)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $editing) { PriceEditor(model: model, part: part) }
    }
}

private struct PriceEditor: View {
    let model: AppModel
    let part: Part
    /// Both start at the saved estimate. The sheet owns them from then on.
    @State private var amount: AmountDraft
    @State private var link: String
    @State private var failure: LocalizedStringResource?
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, part: Part) {
        self.model = model
        self.part = part
        _amount = State(initialValue: AmountDraft(part.price?.amount, currency: part.price?.currency))
        _link = State(initialValue: part.price?.url ?? "")
    }

    private var price: PartPrice? {
        let page = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = amount.value else { return nil }
        let price = PartPrice(amount: value, currency: amount.currency, url: page.isEmpty ? nil : page)
        return page.isEmpty || price.link != nil ? price : nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PartLabel(code: part.code, name: part.name)
                    AmountField(title: "price.perPiece", draft: $amount, used: model.currencies)
                    TextField("price.link", text: $link)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if price == nil, amount.value != nil { ErrorLabel(message: "price.link.invalid") }
                    if let failure { ErrorLabel(message: failure) }
                } footer: {
                    SectionText("price.help")
                }
                .listRowBackground(Palette.surface)
                if part.price != nil {
                    Button("price.remove", role: .destructive) { save(nil) }
                        .dangerRow()
                        .listRowBackground(Palette.surface)
                }
            }
            .sheetBackground()
            .navigationTitle("price.estimate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("bom.save") { save(price) }.disabled(price == nil)
                }
            }
        }
        .sheetHeight()
    }

    private func save(_ price: PartPrice?) {
        failure = model.enqueue(LedgerCommand(type: .setPrice, partID: part.id, price: price), label: part.code)
        if failure == nil { dismiss() }
    }
}

/// One line above a project's parts. It opens what the total is made of.
struct CostRow: View {
    let cost: ProjectCost

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            LabeledContent("cost.title") {
                Group {
                    if cost.total.isEmpty { Text("cost.none") } else { Text(verbatim: Money.format(cost.total)) }
                }
                .foregroundStyle(Palette.text)
            }
            .font(.headline)
            Text("cost.priced \(cost.priced) \(cost.counted)").font(.footnote).foregroundStyle(Palette.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cost")
    }
}

struct CostView: View {
    let model: AppModel
    let projectID: Project.ID

    var body: some View {
        if let project = model.projects.first(where: { $0.id == projectID }) {
            let cost = ProjectCost(project)
            let known = cost.lines.filter { !$0.paid.isEmpty || !$0.estimated.isEmpty }
            List {
                Section {
                    amounts("cost.paid", cost.paid)
                    amounts("cost.estimated", cost.estimated)
                    amounts("cost.total", cost.total).font(.headline)
                } footer: {
                    SectionText("cost.footer")
                }
                .listRowBackground(Palette.surface)
                if !cost.unpriced.isEmpty {
                    Section(titled: "cost.unpriced") {
                        ForEach(cost.unpriced) { line in
                            NavigationLink(value: line.id) { PartLabel(code: line.status.part.code, name: line.status.part.name) }
                        }
                    }
                    .listRowBackground(Palette.surface)
                }
                if !known.isEmpty {
                    Section(titled: "cost.parts") {
                        ForEach(known) { line in
                            NavigationLink(value: line.id) { CostLine(line: line) }
                        }
                    }
                    .listRowBackground(Palette.surface)
                }
            }
            .screenBackground()
            .navigationTitle("cost.title")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await model.sync() }
        } else {
            ContentUnavailableView("projects.missing", systemImage: "questionmark.folder")
                .background(Palette.background)
        }
    }

    private func amounts(_ title: LocalizedStringKey, _ values: [String: Decimal]) -> some View {
        LabeledContent(title) {
            // Two currencies are two amounts, one under the other.
            VStack(alignment: .trailing, spacing: Space.tight) {
                if values.isEmpty { Text("cost.nothing") }
                ForEach(values.keys.sorted(), id: \.self) { Text(verbatim: Money.format(values[$0] ?? 0, $0)) }
            }
            .monospacedDigit()
            .foregroundStyle(Palette.secondary)
        }
    }
}

private struct CostLine: View {
    let line: ProjectCost.Line

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            PartLabel(code: line.status.part.code, name: line.status.part.name)
            if !line.paid.isEmpty {
                Text("cost.line.paid \(Money.format(line.paid))").font(.footnote).foregroundStyle(Palette.text)
            }
            if !line.estimated.isEmpty {
                Text("cost.line.estimated \(Money.format(line.estimated)) \(line.rest)")
                    .font(.footnote).foregroundStyle(Palette.secondary)
            }
        }
    }
}

#if DEBUG
#Preview("Cost") {
    let model = AppModel.inventoryPreview
    NavigationStack { CostView(model: model, projectID: model.projects[1].id) }
}
#Preview("Estimate") {
    let model = AppModel.inventoryPreview
    List { EstimateRow(model: model, part: model.parts[0].part) }
}
#endif
