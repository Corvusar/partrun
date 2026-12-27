import SwiftUI

/// Everything, one project, or one stop of the run.
enum RunScope: Hashable {
    case all, project(String), stop(UUID)

    func list(_ parts: [PartStatus], itinerary: Itinerary) -> RunList {
        switch self {
        case .all: return RunList(parts, project: nil)
        case .project(let name): return RunList(parts, project: name)
        case .stop(let shop):
            let here = Set(itinerary.leg(shop)?.stop.partIDs ?? [])
            return RunList(parts.filter { here.contains($0.id) }, project: nil)
        }
    }

    var project: String? {
        if case .project(let name) = self { name } else { nil }
    }

    func title(_ itinerary: Itinerary) -> String? {
        switch self {
        case .all: return nil
        case .project(let name): return name
        case .stop(let shop): return itinerary.leg(shop)?.shop.name
        }
    }
}

struct ScopeFilter: View {
    let projects: [String]
    let stops: [Itinerary.Leg]
    @Binding var selection: RunScope

    var body: some View {
        Menu {
            Picker("run.scope", selection: $selection) {
                Text("run.scope.all").tag(RunScope.all)
                if !stops.isEmpty {
                    Section("run.scope.stops") {
                        ForEach(stops) { Text($0.shop.name).tag(RunScope.stop($0.shop.id)) }
                    }
                }
                if !projects.isEmpty {
                    Section("run.scope.projects") {
                        ForEach(projects, id: \.self) { Text($0).tag(RunScope.project($0)) }
                    }
                }
            }
        } label: {
            Label("run.scope", systemImage: selection == .all
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityValue(selection == .all ? Text("run.scope.all") : Text(verbatim: label))
    }

    private var label: String {
        switch selection {
        case .all: ""
        case .project(let name): name
        case .stop(let shop): stops.first { $0.shop.id == shop }?.shop.name ?? ""
        }
    }
}
