import SwiftUI

@main
struct PartRunApp: App {
    @State private var model = AppModel()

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
