import SwiftUI

/// Compact sync status pill on Run. Quiet when current; prominent when offline, paused or pending.
struct SyncPill: View {
    let model: AppModel
    @Binding var showDetails: Bool

    private var needsAttention: Bool {
        model.unsentCount > 0 || model.syncStatus == .offline || model.syncStatus == .paused
    }

    private var reviewCount: Int {
        model.refusedPurchases.count + model.pendingEdits.count { $0.rejected }
    }

    private var statusText: LocalizedStringResource {
        if reviewCount > 0 { return "run.sync.review \(reviewCount)" }
        let pending = model.unsentCount
        switch model.syncStatus {
        case .paused:
            if pending > 0 { return "run.sync.paused \(pending)" }
            return "sync.paused"
        case .offline:
            if pending > 0 { return "run.sync.offline \(pending)" }
            return "run.sync.disconnected"
        case .syncing: return "sync.syncing"
        case .current:
            if pending > 0 { return "sync.pending \(pending)" }
            return "run.sync.current"
        }
    }

    private var symbol: Image {
        if reviewCount > 0 { return Image(systemName: "exclamationmark.triangle") }
        switch model.syncStatus {
        case .paused: return Image(systemName: "pause.circle")
        case .offline: return Image(systemName: "wifi.slash")
        case .syncing: return Image(systemName: "arrow.triangle.2.circlepath")
        case .current: return Image(systemName: model.unsentCount > 0 ? "iphone" : "checkmark.icloud")
        }
    }

    var body: some View {
        Button { showDetails.toggle() } label: {
            HStack(spacing: Space.tight) {
                symbol
                if needsAttention || model.syncing { Text(statusText) }
            }
            .foregroundStyle(needsAttention ? Palette.attention : Palette.secondary)
            .font(.caption.weight(.medium))
            .padding(.horizontal, Space.compact)
            .padding(.vertical, Space.tight)
            .background(needsAttention ? Palette.surface : Color.clear, in: .capsule)
            .frame(minWidth: Space.touch, minHeight: Space.touch)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("run.sync.details"))
        .accessibilityValue(Text(statusText))
        .popover(isPresented: $showDetails) {
            VStack(alignment: .leading, spacing: Space.row) {
                SyncLine(status: model.syncStatus, syncedAt: model.syncedAt, pending: model.unsentCount)
                if reviewCount > 0 { Text("run.sync.reviewDetail").foregroundStyle(Palette.attention) }
                Button("sync.now") {
                    showDetails = false
                    Task { await model.sync() }
                }
                .buttonStyle(.secondary)
                .disabled(model.pauseSync || model.syncing)
            }
            .frame(minWidth: 220, alignment: .leading)
            .padding(Space.row)
            .presentationCompactAdaptation(.popover)
        }
    }
}
