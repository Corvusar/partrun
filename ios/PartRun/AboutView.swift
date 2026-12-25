import SwiftUI

/// What PartRun is licensed under, and where to get its source and that of the connected server.
struct AboutView: View {
    static let source = URL(string: "https://github.com/Corvusar/partrun")!

    let model: AppModel
    @State private var serverSource: URL?
    @State private var license = ""

    var body: some View {
        Form {
            Section {
                Text("about.license").foregroundStyle(Palette.text)
                Link("about.source", destination: Self.source)
                // Only a server that was changed has another address.
                if let serverSource, serverSource != Self.source { Link("about.serverSource", destination: serverSource) }
            }
            .listRowBackground(Palette.surface)
            Section(titled: "about.licenseText") {
                Text(verbatim: license)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Palette.text)
                    .textSelection(.enabled)
            }
            .listRowBackground(Palette.surface)
        }
        .screenBackground()
        .navigationTitle("about.title")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let file = Bundle.main.url(forResource: "LICENSE", withExtension: nil) {
                license = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            }
            guard let session = model.session, let api = try? API(session.endpoint.absoluteString) else { return }
            serverSource = try? await api.source()
        }
    }
}

#if DEBUG
#Preview("About") { NavigationStack { AboutView(model: .offlinePreview) } }
#endif
