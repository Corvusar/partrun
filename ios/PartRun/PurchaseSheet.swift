import SwiftUI

struct PurchaseSheet: View {
    let model: AppModel
    let status: PartStatus
    /// Starts at what is left to buy. The sheet owns it from then on.
    @State private var quantity: Int
    @State private var couldNotSave = false
    @State private var paid = AmountDraft()
    @ShowsPrices private var showsPrices
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, status: PartStatus) {
        self.model = model
        self.status = status
        let range = Purchase.quantities
        _quantity = State(initialValue: min(max(status.remaining, range.lowerBound), range.upperBound))
    }

    private var printed: Bool { status.part.isPrinted }
    /// Nobody pays for a copy they printed.
    private var asksPrice: Bool { showsPrices && model.takesPrices && !printed }
    private var valid: Bool { Purchase.quantities.contains(quantity) && (!asksPrice || paid.valid) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.page) {
                    PartLabel(code: status.part.code, name: status.part.name, detail: status.part.spec)
                    QuantityEditor(quantity: $quantity, typing: $typing)
                    PurchaseOutcome(remaining: status.remaining, quantity: quantity, printed: printed)
                    if status.remaining > 1 {
                        QuantityShortcuts(all: min(status.remaining, Purchase.quantities.upperBound), quantity: $quantity)
                    }
                    if asksPrice {
                        AmountField(title: "price.paidTotal", draft: $paid, used: model.currencies)
                            .padding(.horizontal, Space.row)
                            .padding(.vertical, Space.tight)
                            .background(Palette.surface, in: .rect(cornerRadius: Space.corner))
                    }
                    if couldNotSave { ErrorLabel(message: "error.storage") }
                }
                .padding(Space.page)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Palette.background)
            .navigationTitle(printed ? LocalizedStringKey("purchase.printed.title") : "purchase.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("common.done") {
                        // Whichever of the two number pads is up.
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
            .bottomActions {
                Button(printed ? LocalizedStringKey("purchase.printed.save") : "purchase.save") {
                    if model.record(part: status.part, quantity: quantity, lineIDs: status.purchaseLineIDs,
                                    paid: asksPrice ? paid.value : nil, currency: paid.currency) {
                        dismiss()
                    } else {
                        couldNotSave = true
                    }
                }
                .buttonStyle(.primary)
                .disabled(!valid)
            }
        }
        .sheetHeight(tall: asksPrice)
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.selection, trigger: quantity)
    }
}

private struct QuantityEditor: View {
    @Binding var quantity: Int
    @FocusState.Binding var typing: Bool

    var body: some View {
        HStack(spacing: Space.row) {
            step("minus", label: "purchase.fewer", by: -1)
            TextField("purchase.quantity", value: $quantity, format: .number)
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .quantityPad()
                .focused($typing)
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(Palette.surface, in: .rect(cornerRadius: Space.corner))
                .accessibilityIdentifier("purchase.quantity")
            step("plus", label: "purchase.more", by: 1)
        }
    }

    private func step(_ symbol: String, label: LocalizedStringKey, by amount: Int) -> some View {
        Button {
            let range = Purchase.quantities
            quantity = min(max(quantity + amount, range.lowerBound), range.upperBound)
        } label: {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(Palette.action)
                .frame(width: 64, height: 64)
                .background(Palette.actionSoft, in: .circle)
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .disabled(!Purchase.quantities.contains(quantity + amount))
        .accessibilityLabel(label)
    }
}

/// Says what saving will do before it happens.
private struct PurchaseOutcome: View {
    let remaining: Int
    let quantity: Int
    let printed: Bool

    var body: some View {
        Group {
            if !Purchase.quantities.contains(quantity) {
                Text("purchase.outcome.range \(Purchase.quantities.upperBound)").foregroundStyle(Palette.attention)
            } else if quantity < remaining {
                (printed ? Text("purchase.outcome.toPrint \(remaining - quantity)") : Text("purchase.outcome.left \(remaining - quantity)"))
                    .foregroundStyle(Palette.secondary)
            } else if quantity == remaining {
                Label("purchase.outcome.covered", systemImage: "checkmark")
                    .labelStyle(.inline)
                    .foregroundStyle(Palette.done)
            } else {
                Text("purchase.outcome.extra \(quantity - remaining)").foregroundStyle(Palette.attention)
            }
        }
        .font(.subheadline.weight(.medium))
        .multilineTextAlignment(.center)
    }
}

private struct QuantityShortcuts: View {
    let all: Int
    @Binding var quantity: Int

    var body: some View {
        HStack(spacing: Space.row) {
            chip("purchase.one", value: 1)
            chip("purchase.all \(all)", value: all)
        }
    }

    private func chip(_ title: LocalizedStringKey, value: Int) -> some View {
        let selected = quantity == value
        return Button(title) { quantity = value }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(selected ? Palette.action : Palette.secondary)
            .padding(.horizontal, 20)
            .frame(minHeight: Space.touch)
            .background(selected ? Palette.actionSoft : Palette.surface, in: .capsule)
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#if DEBUG
#Preview("Record a purchase") {
    let model = AppModel.preview
    Color.clear.sheet(isPresented: .constant(true)) { PurchaseSheet(model: model, status: model.parts[0]) }
}
#endif
