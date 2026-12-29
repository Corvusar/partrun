import SwiftUI

@main
struct PartRunApp: App {
    @State private var model = AppModel()

    /// On this branch only: a real data race, to prove the sanitizer reports one.
    private final class Planted: @unchecked Sendable { var count = 0 }

    init() {
        guard ProcessInfo.processInfo.environment["PLANTED_RACE"] != nil else { return }
        let planted = Planted()
        for _ in 0..<2 { Thread.detachNewThread { for _ in 0..<50_000 { planted.count += 1 } } }
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}

private struct RootView: View {
    @Bindable var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.session == nil {
                WelcomeView(model: model)
            } else {
                WorkspaceView(model: model)
            }
        }
        .tint(Palette.action)
        .sheet(item: $model.recovery) { recovery in
            RecoveryCard(key: recovery.key)
                .interactiveDismissDisabled()
                .tint(Palette.action)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    // Offline too: a reminder iOS showed starts its cooldown now.
                    await model.updateReminder()
                    await model.sync()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            model.releaseCachedModel()
        }
    }
}
