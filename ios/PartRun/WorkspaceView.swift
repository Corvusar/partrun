import SwiftUI

struct WorkspaceView: View {
    private enum Screen { case run, projects, inventory, agent, settings }

    let model: AppModel
    @State private var screen = Screen.run
    /// A project page to show, asked for from another tab.
    @State private var opening: ProjectLink?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    var body: some View {
        tabs
            .task { await model.sync() }
            .sensoryFeedback(.success, trigger: model.undoable) { _, new in new != nil }
            .onChange(of: model.undoable) { _, purchase in
                guard let purchase, let code = model.part(purchase.partID)?.part.code else { return }
                AccessibilityNotification.Announcement(
                    String(localized: "undo.recorded \(purchase.quantity) \(code)")
                ).post()
            }
            .onChange(of: model.openStop) { _, shop in if shop != nil { screen = .run } }
    }

    @ViewBuilder private var tabs: some View {
        let content = TabView(selection: $screen) {
            Tab("run.title", systemImage: "checklist", value: Screen.run) {
                RunView(model: model, openProjects: { screen = .projects }, openPrint: openPrint)
            }
            Tab("projects.title", systemImage: "folder", value: Screen.projects) {
                ProjectsView(model: model, opening: $opening)
            }
            Tab("inventory.title", systemImage: "shippingbox", value: Screen.inventory) { InventoryView(model: model) }
            Tab("agent.title", systemImage: "bubble.left.and.text.bubble.right", value: Screen.agent) {
                AgentView(model: model)
            }
            .badge(model.waitingOnEngineer)
            Tab("settings.title", systemImage: "gearshape", value: Screen.settings) { SettingsView(model: model) }
        }
        if #available(iOS 26, *) {
            // The owner wants the tabs to hide on scroll. Hidden tabs can't be reached with VoiceOver
            // or Switch Control, so they stay while either is on.
            content.tabBarMinimizeBehavior(voiceOver || switchControl ? .never : .onScrollDown)
        } else {
            content
        }
    }

    /// The Print page of the project Run shows, or of the only one with something to print. Otherwise the list, to pick one.
    private func openPrint(_ name: String?) {
        let waiting = model.projects.filter { $0.unprinted > 0 }
        let project = waiting.first { $0.name == name } ?? (waiting.count == 1 ? waiting[0] : nil)
        opening = project.map { ProjectLink(id: $0.id, page: .print) }
        screen = .projects
    }
}
