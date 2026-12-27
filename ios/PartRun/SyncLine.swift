import SwiftUI

/// Quiet when everything is current, explicit when a purchase exists only on this iPhone.
struct SyncLine: View {
    let status: AppModel.SyncStatus
    let syncedAt: Date?
    let pending: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            if pending > 0 {
                Label("sync.pending \(pending)", systemImage: "iphone")
                    .foregroundStyle(Palette.attention)
            }
            switch status {
            case .paused: Label("sync.paused", systemImage: "pause.circle")
            case .offline: Label("sync.offline", systemImage: "wifi.slash")
            case .syncing: Label("sync.syncing", systemImage: "arrow.triangle.2.circlepath")
            case .current: EmptyView()
            }
            if let syncedAt, status != .syncing {
                // Yesterday's list must not look like this morning's.
                if Calendar.current.isDateInToday(syncedAt) {
                    Text("sync.updated \(syncedAt, format: .dateTime.hour().minute())")
                } else {
                    Text("sync.updated \(syncedAt, format: .dateTime.day().month().hour().minute())")
                }
            }
        }
        .labelStyle(.inline)
        .font(.footnote)
        .foregroundStyle(Palette.secondary)
        .accessibilityElement(children: .combine)
    }
}
