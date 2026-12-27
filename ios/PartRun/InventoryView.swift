import SwiftUI

/// The parts on hand: how many, which projects have them, and what is free. Parts nobody has yet only on request.
struct InventoryView: View {
    let model: AppModel
    @State private var filter = InventoryFilter()
    @State private var query = ""
    @State private var adding = false
    @State private var selection: Part.ID?
    @State private var columns = NavigationSplitViewVisibility.all
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespaces)
        let items = model.parts.filter { filter.matches($0, query: search) }
            .sorted { $0.part.code.localizedStandardCompare($1.part.code) == .orderedAscending }
        // Beside the list there is always something to show. On its own, the list waits for a tap.
        let shown = selection ?? (width == .regular ? items.first?.id : nil)
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $selection) {
                PendingChanges(model: model)
                if !model.parts.isEmpty {
                    Section {
                        Picker("inventory.show", selection: $filter.stock) {
                            Text(filter.missing ? LocalizedStringKey("inventory.all") : "inventory.onHand")
                                .tag(InventoryFilter.Stock.onHand)
                            Text("inventory.free").tag(InventoryFilter.Stock.free)
                            Text("inventory.onOrder").tag(InventoryFilter.Stock.onOrder)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("inventoryStock")
                        if filter.narrowed { ActiveFilters(filter: $filter) }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                ForEach(items) { status in
                    NavigationLink(value: status.id) { InventoryRow(status: status, takesPrices: model.takesPrices) }
                        .listRowBackground(width == .regular && status.id == shown ? Palette.actionSoft : Palette.surface)
                }
            }
            // As a sidebar this would lose the look the list has on its own.
            .listStyle(.insetGrouped)
            .screenBackground()
            .overlay { if items.isEmpty { empty(search) } }
            .navigationTitle("inventory.title")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { FilterMenu(filter: $filter, tags: model.tags) }
                // The same server release takes prices and stock for a new part.
                if model.takesPrices {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { adding = true } label: { Label("stock.add", systemImage: "plus") }
                            .accessibilityIdentifier("addStock")
                    }
                }
            }
            .sheet(isPresented: $adding) { AddStockSheet(model: model) }
            .refreshable { await model.sync() }
            .searchable(text: $query, tokens: $filter.tokens, prompt: "inventory.search") { TokenLabel(token: $0) }
            .searchSuggestions {
                // Only while nothing is typed: a suggestion list covers the parts that were found.
                if search.isEmpty, !filter.narrowed {
                    ForEach(suggestions) { TokenLabel(token: $0).searchCompletion($0) }
                }
            }
            .toolbar(removing: .sidebarToggle)
        } detail: {
            NavigationStack {
                Group {
                    if let shown { PartDetail(partID: shown, model: model) } else { Palette.background.ignoresSafeArea() }
                }
                .navigationDestination(for: Part.ID.self) { PartDetail(partID: $0, model: model) }
            }
            // Another part starts at its own first page.
            .id(shown)
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var suggestions: [InventoryFilter.Token] {
        InventoryFilter.Kind.allCases.filter { $0 != .all }.map(InventoryFilter.Token.kind)
            + model.tags.map(InventoryFilter.Token.tag)
    }

    /// Whether parts nobody has yet are all that this search or filter would find.
    private func hidesMissing(_ search: String) -> Bool {
        guard filter.stock == .onHand, !filter.missing else { return false }
        var wider = filter
        wider.missing = true
        return model.parts.contains { wider.matches($0, query: search) }
    }

    @ViewBuilder private func empty(_ search: String) -> some View {
        if model.parts.isEmpty {
            ContentUnavailableView("inventory.empty", systemImage: "shippingbox", description: Text("inventory.empty.detail"))
        } else if hidesMissing(search) {
            // An empty list would look as if the workspace had no such part.
            ContentUnavailableView {
                Label("inventory.nothing", systemImage: "shippingbox")
            } description: {
                Text("inventory.empty.detail")
            } actions: {
                Button("inventory.missing") { filter.missing = true }
                    .buttonStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } else if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            ContentUnavailableView {
                Label("inventory.none", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("inventory.showAll") { filter = InventoryFilter() }
                    .buttonStyle(.primary)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

extension InventoryFilter.Kind {
    var title: LocalizedStringResource {
        switch self {
        case .all: "inventory.kind.all"
        case .notPrinted: "inventory.kind.notPrinted"
        case .printed: "inventory.kind.printed"
        case .mechanical: "bom.mechanical"
        case .electronic: "bom.electronic"
        }
    }
}

extension InventoryFilter.Token {
    var title: String {
        switch self {
        case .kind(let kind): String(localized: kind.title)
        case .tag(let name): name
        }
    }
}

private struct TokenLabel: View {
    let token: InventoryFilter.Token

    var body: some View {
        switch token {
        case .kind: Label { Text(verbatim: token.title) } icon: { Image(systemName: "shippingbox") }
        case .tag: Label { Text(verbatim: token.title) } icon: { Image(systemName: "tag") }
        }
    }
}

/// Says what the list leaves out, since a forgotten filter looks like missing parts.
private struct ActiveFilters: View {
    @Binding var filter: InventoryFilter

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Space.row) {
                Label("inventory.only \(filter.tokens.map(\.title).formatted(.list(type: .and, width: .narrow)))",
                      systemImage: "line.3.horizontal.decrease.circle.fill")
                    .labelStyle(.inline)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Palette.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("inventory.clear") { filter.tokens = [] }
                    .buttonStyle(.row)
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("clearFilters")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(filter.tokens) { token in
                        Button {
                            filter.tokens.removeAll { $0 == token }
                        } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: token.title)
                                Image(systemName: "xmark").font(.caption2.weight(.bold))
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.action)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Palette.actionSoft, in: .capsule)
                            .frame(minHeight: Space.touch)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.top, Space.tight)
    }
}

private struct FilterMenu: View {
    @Binding var filter: InventoryFilter
    let tags: [String]

    var body: some View {
        Menu {
            Toggle("inventory.missing", isOn: Binding(
                get: { filter.missing },
                // It widens the first segment only, so turning it on goes there.
                set: { on in
                    filter.missing = on
                    if on { filter.stock = .onHand }
                }))
            Picker("inventory.kind", selection: $filter.kind) {
                ForEach(InventoryFilter.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            if !tags.isEmpty {
                Section("inventory.tags") {
                    ForEach(tags, id: \.self) { tag in
                        Toggle(isOn: Binding(
                            get: { filter.tags.contains(tag) },
                            set: { on in if on { filter.tags.append(tag) } else { filter.tags.removeAll { $0 == tag } } })) {
                            Text(verbatim: tag)
                        }
                    }
                }
            }
        } label: {
            Label("inventory.filter", systemImage: filter.narrowed
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityValue(Text(verbatim: filter.tokens.map(\.title).formatted(.list(type: .and, width: .narrow))))
        .accessibilityIdentifier("inventoryFilter")
    }
}

private struct InventoryRow: View {
    let status: PartStatus
    let takesPrices: Bool
    @ShowsPrices private var showsPrices
    @Environment(\.dynamicTypeSize) private var typeSize

    private var accessibilitySummary: String {
        let part = status.part
        var segments = [part.code, part.name]
        if status.onHand > 0 {
            segments.append(String(localized: "onHand.counts \(status.onHand) \(part.freePieces)"))
        } else {
            segments.append(String(localized: "inventory.nothing"))
        }
        for line in part.requirements {
            segments.append(String(localized: "inventory.project \(line.project) \(min(line.held, line.quantity)) \(line.quantity)"))
        }
        if part.incoming > 0 {
            segments.append(part.isPrinted
                            ? String(localized: "build.printingCount \(part.incoming)")
                            : String(localized: "inventory.incoming \(part.incoming)"))
        }
        if let installed = part.installed, installed > 0 {
            segments.append(String(localized: "stock.installedCount \(installed)"))
        }
        if !part.tagNames.isEmpty { segments.append(part.tagNames.joined(separator: ", ")) }
        return segments.joined(separator: ". ")
    }

    var body: some View {
        let part = status.part
        let held = part.freePieces - status.freeStock
        let headerLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.tight))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Space.row))
        VStack(alignment: .leading, spacing: 6) {
            headerLayout {
                PartLabel(code: part.code, name: part.name)
                stockBadge(part)
            }
            if !part.requirements.isEmpty {
                Text(part.requirements.map {
                    String(localized: "inventory.project \($0.project) \(min($0.held, $0.quantity)) \($0.quantity)")
                }.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }
            let hasChips = part.isPrinted || part.incoming > 0 || (part.installed ?? 0) > 0
                || (takesPrices && showsPrices && part.price?.value != nil)
            if hasChips {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        if part.isPrinted {
                            Chip(text: String(localized: "inventory.kind.printed"), systemImage: "printer",
                                 tint: Palette.secondary, background: Palette.background)
                        }
                        if part.incoming > 0 {
                            Chip(text: part.isPrinted
                                 ? String(localized: "build.printingCount \(part.incoming)")
                                 : String(localized: "inventory.incoming \(part.incoming)"),
                                 tint: Palette.action, background: Palette.actionSoft)
                        }
                        if let installed = part.installed, installed > 0 {
                            Chip(text: String(localized: "stock.installedCount \(installed)"),
                                 tint: Palette.done, background: Palette.doneSoft)
                        }
                        if takesPrices, showsPrices, let price = part.price, let value = price.value {
                            Chip(text: Money.format(value, price.currency),
                                 tint: Palette.secondary, background: Palette.background)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if held > 0 {
                Label("onHand.review \(held)", systemImage: "exclamationmark.triangle").labelStyle(.inline)
                    .font(.footnote).foregroundStyle(Palette.attention)
            }
            if !part.tagNames.isEmpty {
                Label { Text(verbatim: part.tagNames.joined(separator: " · ")) } icon: { Image(systemName: "tag") }
                    .labelStyle(.inline)
                    .font(.caption)
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, Space.tight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilitySummary))
        .accessibilityIdentifier("inventory-\(part.code)")
    }

    @ViewBuilder private func stockBadge(_ part: Part) -> some View {
        if status.onHand > 0 {
            VStack(alignment: .trailing, spacing: 2) {
                Text("inventory.onHandShort \(status.onHand)")
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Palette.text)
                if part.freePieces > 0 {
                    Text("inventory.freeShort \(part.freePieces)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.done)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(part.freePieces > 0 ? Palette.doneSoft : Palette.background, in: .rect(cornerRadius: 10))
        } else {
            Text("inventory.nothing")
                .font(.caption.weight(.medium))
                .foregroundStyle(Palette.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Palette.background, in: .capsule)
        }
    }
}

/// Puts pieces on the shelf that no project asked for: a part you already have, or a new one.
private struct AddStockSheet: View {
    let model: AppModel
    @State private var selected = ""
    @State private var draft = PartDraft()
    @State private var quantity = "1"
    @State private var paid = AmountDraft()
    @State private var tags = ""
    @State private var failure: LocalizedStringResource?
    @ShowsPrices private var showsPrices
    @Environment(\.dismiss) private var dismiss

    private var names: [String] { TagText.split(tags) }
    private var valid: Bool {
        guard let count = Int(quantity), (1...999_999).contains(count), !showsPrices || paid.valid else { return false }
        return !selected.isEmpty || draft.valid && TagText.valid(names)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("bom.part", selection: $selected) {
                        Text("bom.newPart").tag("")
                        Section("bom.otherParts") {
                            ForEach(model.parts) { status in
                                Text(verbatim: status.part.code + " · " + status.part.name).tag(status.id)
                            }
                        }
                    }
                    LabeledContent("bom.quantity") {
                        TextField("bom.quantity", text: $quantity).quantityPad()
                            .multilineTextAlignment(.trailing).accessibilityIdentifier("addStock.quantity")
                    }
                    if showsPrices { AmountField(title: "price.paidTotal", draft: $paid, used: model.currencies) }
                } footer: {
                    SectionText("inventory.add.help")
                }
                .listRowBackground(Palette.surface)
                if selected.isEmpty {
                    Section(titled: "bom.newPart") {
                        NewPartFields(draft: $draft)
                        TextField("tags.field", text: $tags).autocorrectionDisabled()
                        if !TagText.valid(names) { ErrorLabel(message: "tags.invalid") }
                    }
                    .listRowBackground(Palette.surface)
                }
                if let failure { ErrorLabel(message: failure).listRowBackground(Palette.surface) }
            }
            .sheetBackground()
            .navigationTitle("stock.add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("bom.save", action: save).disabled(!valid) }
            }
        }
    }

    private func save() {
        let count = String(Int(quantity) ?? 0)
        let amount = showsPrices ? paid.value : nil
        let currency = amount == nil ? nil : paid.currency
        if let part = model.part(selected)?.part {
            failure = model.enqueue(LedgerCommand(type: .receive, partID: part.id, quantity: count, stockOnly: true,
                                                  paid: amount, currency: currency), label: part.code)
        } else {
            failure = model.enqueue(LedgerCommand(type: .addStock, part: draft.part(tags: names), quantity: count,
                                                  paid: amount, currency: currency), label: draft.code)
        }
        if failure == nil { dismiss() }
    }
}

#if DEBUG
#Preview("Inventory") { InventoryView(model: .inventoryPreview) }
#Preview("Printed") { InventoryView(model: .buildPreview) }
#Preview("Add stock") { AddStockSheet(model: .inventoryPreview) }
#endif
