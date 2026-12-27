import SwiftUI

extension AppModel {
    /// Reserves free stock for this part's lines still to buy, so Run stops asking for it.
    /// The server takes the oldest lots first and skips lots held for review.
    func useStock(_ status: PartStatus, lineIDs: [UUID]? = nil) -> LocalizedStringResource? {
        var command = LedgerCommand(type: .useStock, partID: status.part.id)
        command.lineIDs = lineIDs
        return enqueue(command, label: status.part.code)
    }

    /// Moves another project's reservation to this line. That project then needs to buy them again.
    func borrow(_ status: PartStatus, quantity: Int, to line: UUID, from lender: UUID) -> LocalizedStringResource? {
        var command = LedgerCommand(type: .borrow, lineID: line, quantity: String(quantity))
        command.fromLineID = lender
        return enqueue(command, label: status.part.code)
    }
}

/// Under a Run row: "8 free in stock · Use 3", or in a project's view with nothing free,
/// "Robot V2 has 3 reserved · Borrow".
struct StockLine: View {
    let status: PartStatus
    let offer: StockOffer
    let model: AppModel
    @State private var failure: LocalizedStringResource?
    @State private var lending = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            HStack(spacing: Space.row) {
                switch offer {
                case let .use(count, lineIDs):
                    caption { Text("run.freeStock \(status.freeStock)") }
                    Button("run.useStock \(count)") { failure = model.useStock(status, lineIDs: lineIDs) }
                        .modifier(StockButton())
                        .accessibilityLabel(Text("run.useStock.label \(count) \(status.part.code)"))
                        .accessibilityIdentifier("useStock.\(status.id)")
                case let .borrow(count, target, lenders):
                    caption {
                        if lenders.count == 1, let lender = lenders.first {
                            Text("run.reservedFor \(lender.project) \(lender.reserved ?? 0)")
                        } else {
                            Text("run.reservedElsewhere \(lenders.reduce(0) { $0 + ($1.reserved ?? 0) })")
                        }
                    }
                    Button("run.borrow") { lending = true }
                        .modifier(StockButton())
                        .accessibilityLabel(Text("run.borrow.label \(status.part.code)"))
                        .accessibilityIdentifier("borrow.\(status.id)")
                        .confirmationDialog(Text("run.borrow.title \(status.part.code)"), isPresented: $lending,
                                            titleVisibility: .visible) {
                            ForEach(lenders) { lender in
                                let take = min(count, lender.reserved ?? 0)
                                Button("run.borrow.from \(take) \(lender.project)") {
                                    if let source = lender.lineID {
                                        failure = model.borrow(status, quantity: take, to: target, from: source)
                                    }
                                }
                            }
                        } message: {
                            Text("run.borrow.message")
                        }
                }
            }
            if let failure { ErrorLabel(message: failure).font(.footnote) }
        }
    }

    private func caption(@ViewBuilder _ text: () -> some View) -> some View {
        Label { text() } icon: { Image(systemName: "shippingbox") }
            .font(.subheadline)
            .foregroundStyle(Palette.secondary)
    }
}

private struct StockButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderless)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Palette.action)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Palette.actionSoft, in: .capsule)
            .frame(minHeight: Space.touch)
            .contentShape(.rect)
    }
}

#if DEBUG
#Preview("Free in stock") {
    let model = AppModel.inventoryPreview
    StockLine(status: model.parts[0], offer: .use(1, lineIDs: nil), model: model).padding()
}
#endif
