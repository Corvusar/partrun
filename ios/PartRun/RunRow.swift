import SwiftUI

struct RunRow: View {
    let status: PartStatus
    let model: AppModel
    @Binding var recording: PartStatus?
    var showing: Binding<PartStatus?>? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.row))
            : AnyLayout(HStackLayout(spacing: Space.row))
        layout {
            Button { recording = status } label: {
                QuantityRing(remaining: status.remaining, progress: status.progress)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("purchase.record.part \(status.part.code)"))
            .accessibilityValue(Text("run.remaining \(status.remaining)"))
            .accessibilityIdentifier("record.\(status.id)")
            VStack(alignment: .leading, spacing: Space.tight) {
                NavigationLink(value: RunPartRoute(id: status.id, project: status.project)) {
                    VStack(alignment: .leading, spacing: Space.tight) {
                        PartLabel(code: status.part.code, name: status.part.name, detail: status.project ?? status.projects)
                        if status.part.needsReview == true {
                            Label("parts.review", systemImage: "exclamationmark.triangle")
                                .labelStyle(.inline)
                                .font(.footnote).foregroundStyle(Palette.attention)
                        }
                    }
                }
                if let offer = status.stockOffer(project: status.project) {
                    StockLine(status: status, offer: offer, model: model)
                }
            }
        }
        .padding(.vertical, Space.tight)
        .listRowBackground(Palette.surface)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if status.remaining > 0 { recordRemaining.tint(Palette.done) }
        }
        .contextMenu {
            if status.remaining > 0 {
                recordRemaining
                if status.remaining > 1 {
                    Button {
                        model.record(status, quantity: 1)
                    } label: {
                        Label("run.gotOne", systemImage: "plus.circle")
                    }
                }
            }
            if let showing {
                Button { showing.wrappedValue = status } label: {
                    Label("counter.show", systemImage: "rectangle.portrait.on.rectangle.portrait")
                }
            }
            Button { UIPasteboard.general.string = status.part.code } label: {
                Label("run.copyCode", systemImage: "doc.on.doc")
            }
        }
    }

    @ViewBuilder private var recordRemaining: some View {
        if status.canRecordAll {
            Button { model.record(status, quantity: status.remaining) } label: {
                Label("run.gotAll \(status.remaining)", systemImage: "checkmark.circle")
            }
        } else {
            Button { recording = status } label: {
                Label("purchase.title", systemImage: "plus.circle")
            }
        }
    }
}
