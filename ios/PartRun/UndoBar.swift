import SwiftUI

struct UndoBar: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack {
            if let purchase = model.undoable, let part = model.part(purchase.partID)?.part {
                HStack(spacing: Space.row) {
                    TimelineView(.periodic(from: model.undoWindow.lowerBound, by: reduceMotion ? 1 : 0.1)) { tick in
                        let window = model.undoWindow
                        let duration = window.upperBound.timeIntervalSince(window.lowerBound)
                        let left = window.upperBound.timeIntervalSince(tick.date)
                        let fraction = min(1, max(0, left / max(duration, 1)))
                        ZStack {
                            Circle().trim(from: 0, to: CGFloat(fraction))
                                .stroke(lineWidth: 2).rotationEffect(.degrees(-90))
                            Image(systemName: "checkmark").font(.caption)
                        }
                    }
                    .frame(width: Space.page, height: Space.page)
                    .foregroundStyle(Palette.done)
                    .accessibilityHidden(true)
                    Text("undo.recorded \(purchase.quantity) \(part.code)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.undo(purchase.id) } label: {
                        Text("undo.action")
                            .padding(.horizontal, Space.row)
                            .frame(minHeight: Space.touch)
                            .contentShape(.rect)
                    }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Palette.action)
                    .background(Palette.actionSoft, in: .capsule)
                }
                .padding(.leading, Space.inset)
                .padding(.trailing, Space.compact)
                .padding(.vertical, 6)
                .glassPill(interactive: false)
                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                .padding(.horizontal, Space.page)
                .padding(.bottom, Space.row)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: model.undoable)
    }
}
