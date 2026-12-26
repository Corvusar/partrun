import SwiftUI

struct StockView: View {
    let model: AppModel
    let partID: String
    @State private var operation: StockOperation?
    @ShowsPrices private var showsPrices
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        List {
            PendingChanges(model: model)
            if let p = model.part(partID)?.part {
                let lots = p.lots ?? []
                let free = lots.reduce(0) { $0 + $1.free }
                let tileLayout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: Space.tight))
                    : AnyLayout(HStackLayout(spacing: Space.row))
                Section {
                    tileLayout {
                        StockStatTile("stock.onHand", value: p.onHand, accent: Palette.text)
                        StockStatTile("stock.free", value: free, accent: free > 0 ? Palette.done : Palette.secondary)
                        StockStatTile("stock.reserved", value: max(0, p.onHand - free), accent: Palette.action)
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    if let installed = p.installed, installed > 0 {
                        CountRow("stock.installed", installed)
                    }
                    Button { operation = .add } label: {
                        Label("stock.add", systemImage: "plus.circle")
                    }
                } header: { Text(p.code).foregroundStyle(Palette.secondary) }
                .listRowBackground(Palette.surface)
                if let orders = p.orders, !orders.isEmpty {
                    Section(titled: "stock.orders") {
                        ForEach(orders) { order in
                            VStack(alignment: .leading, spacing: Space.tight) {
                                Text(order.project).font(.headline)
                                Text("stock.awaiting \(order.remaining) \(order.quantity)")
                                RowActions {
                                    Button("stock.receive") { operation = .receive(order) }
                                    Button("stock.cancel") { operation = .cancel(order) }
                                }
                            }
                        }
                    }
                    .listRowBackground(Palette.surface)
                }
                if !p.requirements.isEmpty {
                    Section(titled: "stock.demand") {
                        ForEach(p.requirements) { line in
                            VStack(alignment: .leading, spacing: Space.tight) {
                                Text(line.project).font(.headline)
                                Text("stock.line \(line.reserved ?? 0) \(line.incoming ?? 0) \(line.toBuy ?? 0)")
                                    .font(.subheadline).foregroundStyle(Palette.secondary)
                                if let installed = line.installed, installed > 0 {
                                    Text("stock.installedCount \(installed)")
                                        .font(.subheadline).foregroundStyle(Palette.secondary)
                                }
                                LineActions(part: p, line: line) { operation = $0 }
                            }
                        }
                    }
                    .listRowBackground(Palette.surface)
                }
                if !lots.isEmpty {
                    Section(titled: "stock.receipts") {
                        ForEach(lots) { lot in
                            HStack(alignment: .top, spacing: Space.row) {
                                VStack(alignment: .leading, spacing: Space.tight) {
                                    Text("stock.lot \(lot.quantity) \(lot.free)").font(.headline)
                                    Text(lot.caption).font(.footnote).foregroundStyle(Palette.secondary)
                                    if let installed = lot.installed, installed > 0 {
                                        Text("stock.installedCount \(installed)")
                                            .font(.footnote).foregroundStyle(Palette.secondary)
                                    }
                                    if showsPrices, let value = lot.paid.flatMap(Money.decimal), let currency = lot.currency {
                                        Text("cost.line.paid \(Money.format(value, currency))")
                                            .font(.footnote).foregroundStyle(Palette.secondary)
                                    }
                                    if lot.review { Label("parts.review", systemImage: "exclamationmark.triangle").labelStyle(.inline).foregroundStyle(Palette.attention) }
                                    if lot.free > 0 && p.requirements.contains(where: { ($0.toBuy ?? 0) > 0 }) {
                                        Button("stock.allocate") { operation = .allocate(lot) }
                                            .buttonStyle(.row)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                let canPay = showsPrices && model.takesPrices
                                let canReverse = (lot.installed ?? 0) == 0
                                if canPay || canReverse {
                                    Menu {
                                        if canPay {
                                            Button(lot.paid == nil ? LocalizedStringKey("price.addPaid") : "price.editPaid",
                                                   systemImage: "banknote") { operation = .pay(lot) }
                                        }
                                        if canReverse {
                                            Button("stock.reverse", systemImage: "arrow.uturn.backward", role: .destructive) {
                                                operation = .reverse(lot)
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                            .foregroundStyle(Palette.action)
                                            .frame(width: Space.touch, height: Space.touch)
                                            .contentShape(.rect)
                                    }
                                    .accessibilityLabel(Text("stock.more"))
                                }
                            }
                        }
                    }
                    .listRowBackground(Palette.surface)
                }
            }
        }
        .screenBackground()
        .navigationTitle("stock.title")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.sync() }
        .sheet(item: $operation) { choice in
            if let part = model.part(partID)?.part {
                StockConfirmation(model: model, part: part, operation: choice)
            }
        }
    }
}

private struct StockStatTile: View {
    let title: LocalizedStringKey
    let value: Int
    let accent: Color
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ title: LocalizedStringKey, value: Int, accent: Color) {
        self.title = title
        self.value = value
        self.accent = accent
    }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                LabeledContent(title) {
                    Text(value, format: .number)
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                }
                .padding(.horizontal, Space.row)
            } else {
                VStack(spacing: 2) {
                    Text(value, format: .number)
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Palette.background, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

/// What a project's line can do with its pieces. Side by side while the titles fit.
private struct LineActions: View {
    let part: Part
    let line: Part.Requirement
    let choose: (StockOperation) -> Void

    var body: some View {
        let order = (line.toBuy ?? 0) > 0, install = part.installed != nil && (line.reserved ?? 0) > 0
        let putBack = (line.installed ?? 0) > 0
        if order || install || putBack {
            RowActions {
                if order { Button("stock.order") { choose(.order(line)) } }
                if install { Button("stock.install") { choose(.install(line)) } }
                if putBack { Button("stock.putBack") { choose(.putBack(line)) } }
            }
        }
    }
}

private extension Lot {
    var caption: String {
        (receivedAt?.formatted(date: .abbreviated, time: .shortened) ?? String(received.prefix(10)))
            + " · " + id.uuidString.prefix(6)
    }
}

private enum StockOperation: Identifiable {
    case add, order(Part.Requirement), allocate(Lot), receive(OpenOrder), cancel(OpenOrder), reverse(Lot)
    case install(Part.Requirement), putBack(Part.Requirement), pay(Lot)
    var id: String {
        switch self {
        case .add: "add"
        case .order(let line): "order-\(line.id)"
        case .allocate(let lot): "allocate-\(lot.id.uuidString)"
        case .receive(let order): "receive-\(order.id.uuidString)"
        case .cancel(let order): "cancel-\(order.id.uuidString)"
        case .reverse(let lot): "reverse-\(lot.id.uuidString)"
        case .install(let line): "install-\(line.id)"
        case .putBack(let line): "putBack-\(line.id)"
        case .pay(let lot): "pay-\(lot.id.uuidString)"
        }
    }
    var title: LocalizedStringKey {
        switch self {
        case .add: "stock.add"
        case .order: "stock.order"
        case .allocate: "stock.allocate"
        case .receive: "stock.receive"
        case .cancel: "stock.cancel"
        case .reverse: "stock.reverse"
        case .install: "stock.install"
        case .putBack: "stock.putBack"
        case .pay: "price.paid"
        }
    }
    /// The server takes at most what is there, or moves nothing, so these are safe to queue behind other changes.
    var clamped: Bool {
        switch self {
        case .install, .putBack, .pay: true
        default: false
        }
    }
}

private struct StockConfirmation: View {
    let model: AppModel
    let part: Part
    let operation: StockOperation
    @State private var projectLine: UUID?
    /// Starts at one, or at every piece the line has to install or put back.
    @State private var quantity: String
    @State private var reason = ""
    /// Starts at what the receipt says it cost.
    @State private var paid: AmountDraft
    @ShowsPrices private var showsPrices
    @State private var failure: LocalizedStringResource?
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, part: Part, operation: StockOperation) {
        self.model = model
        self.part = part
        self.operation = operation
        let start = switch operation {
        case .install(let line): line.reserved ?? 1
        case .putBack(let line): line.installed ?? 1
        default: 1
        }
        _quantity = State(initialValue: String(start))
        if case .pay(let lot) = operation {
            _paid = State(initialValue: AmountDraft(lot.paid, currency: lot.currency))
        } else {
            _paid = State(initialValue: AmountDraft())
        }
    }

    private var asksPrice: Bool {
        guard showsPrices, model.takesPrices else { return false }
        return switch operation {
        case .add, .receive: !part.isPrinted
        case .pay: true
        default: false
        }
    }
    private var blocked: Bool { model.state.unsent > 0 && !operation.clamped }
    private var lines: [Part.Requirement] { part.requirements.filter { ($0.toBuy ?? 0) > 0 } }
    private var selected: Part.Requirement? { lines.first { $0.lineID == projectLine } }
    private var maximum: Int? {
        switch operation {
        case .add: 999999
        case .order(let line): line.toBuy ?? 0
        case .receive(let order): order.remaining
        case .allocate(let lot): min(lot.free, selected?.toBuy ?? 0)
        case .install(let line): line.reserved ?? 0
        case .putBack(let line): line.installed ?? 0
        default: nil
        }
    }

    private var command: LedgerCommand? {
        let q = Int(quantity) ?? 0
        if let maximum, q < 1 || q > maximum { return nil }
        if asksPrice, !paid.valid { return nil }
        let amount = asksPrice ? paid.value : nil, currency = amount == nil ? nil : paid.currency
        switch operation {
        case .add:
            return .init(type: .receive, partID: part.id, quantity: String(q), stockOnly: true,
                         paid: amount, currency: currency)
        case .order(let line):
            return .init(type: .order, lineID: line.lineID, baseRevision: line.revision, quantity: String(q))
        case .allocate(let lot):
            guard let line = selected else { return nil }
            return .init(type: .allocate, lineID: line.lineID, baseRevision: line.revision,
                         quantity: String(q), receiptID: lot.id)
        case .receive(let order):
            return .init(type: .receive, partID: part.id, quantity: String(q), orderID: order.id,
                         paid: amount, currency: currency)
        case .cancel(let order):
            return .init(type: .cancel, orderID: order.id)
        case .reverse(let lot):
            let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...100).contains(why.unicodeScalars.count) else { return nil }
            return .init(type: .reverse, receiptID: lot.id, reason: why)
        case .install(let line):
            return .init(type: .install, lineID: line.lineID, quantity: String(q))
        case .putBack(let line):
            return .init(type: .uninstall, lineID: line.lineID, quantity: String(q))
        case .pay(let lot):
            return .init(type: .setPaid, receiptID: lot.id, paid: amount, currency: currency)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PartLabel(code: part.code, name: part.name)
                    switch operation {
                    case .add: Text("stock.addHelp")
                    case .order(let line): Text(line.project)
                    case .allocate(let lot):
                        Text(lot.caption)
                        Picker("stock.target", selection: $projectLine) {
                            Text("stock.choose").tag(nil as UUID?)
                            ForEach(lines, id: \.lineID) { line in Text(line.project).tag(line.lineID) }
                        }
                    case .receive(let order): Text(order.project)
                    case .cancel(let order):
                        Text(order.project)
                        Text("stock.cancelHelp \(order.remaining)")
                    case .reverse(let lot):
                        Text(lot.caption)
                        Text("stock.reverseHelp \(lot.quantity)")
                        TextField("stock.reason", text: $reason)
                    case .install(let line):
                        Text(line.project)
                        Text("stock.installHelp")
                    case .putBack(let line):
                        Text(line.project)
                        Text("stock.putBackHelp")
                    case .pay(let lot):
                        Text("stock.lot \(lot.quantity) \(lot.free)")
                        Text(lot.caption)
                    }
                    if let maximum, maximum > 0 {
                        LabeledContent("bom.quantity") {
                            TextField("bom.quantity", text: $quantity)
                                .quantityPad().multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("stock.quantity")
                        }
                        Button("stock.useAll \(maximum)") { quantity = String(maximum) }
                    }
                    if asksPrice { AmountField(title: "price.paidTotal", draft: $paid, used: model.currencies) }
                    if let failure { ErrorLabel(message: failure) }
                }
                .listRowBackground(Palette.surface)
            }
            .sheetBackground()
            .navigationTitle(operation.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("stock.confirm") {
                        guard let command else { return }
                        failure = model.enqueue(command, label: part.code)
                        if failure == nil { dismiss() }
                    }
                    .disabled(command == nil || blocked)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if blocked { Text("stock.wait").font(.footnote).padding(Space.row) }
            }
        }
    }
}

#if DEBUG
#Preview("Stock") { NavigationStack { StockView(model: .inventoryPreview, partID: "bearing") } }
#Preview("Reserve stock") {
    let part = AppModel.inventoryPreview.parts.first { $0.id == "bearing" }!.part
    StockConfirmation(model: .inventoryPreview, part: part, operation: .allocate(part.lots![0]))
}
#endif
