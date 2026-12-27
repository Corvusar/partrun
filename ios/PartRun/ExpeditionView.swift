import MapKit
import SwiftUI

extension AppModel {
    /// Older servers have no shops, so there is nothing to save them to.
    var canPlan: Bool { state.workspace.shops != nil && state.edits?.first?.rejected != true }

    func save(_ shop: Shop) -> LocalizedStringResource? {
        enqueue(LedgerCommand(type: .saveShop, name: shop.name, shopID: shop.id, address: shop.address,
                              latitude: shop.latitude, longitude: shop.longitude, note: shop.note), label: shop.name)
    }

    func delete(_ shop: Shop) -> LocalizedStringResource? {
        enqueue(LedgerCommand(type: .deleteShop, shopID: shop.id), label: shop.name)
    }

    /// Sends the whole run. The last plan wins.
    func plan(_ stops: [RunStop]) -> LocalizedStringResource? {
        enqueue(LedgerCommand(type: .planRun, stops: stops), label: String(localized: "expedition.title"))
    }

    var runStops: [RunStop] { itinerary.legs.map(\.stop) }
}

enum ExpeditionRoute: Hashable {
    case expedition, stop(UUID)
}

/// The ordered run through saved shops.
struct ExpeditionView: View {
    let model: AppModel
    @State private var adding = false
    @State private var editing: Shop?
    @State private var creating = false
    @State private var deleting: Shop?
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let itinerary = model.itinerary
        let planned = Set(itinerary.legs.map(\.shop.id))
        let saved = model.shops.filter { !planned.contains($0.id) }
        List {
            if let failure { ErrorLabel(message: failure).listRowBackground(Color.clear) }
            if !itinerary.legs.isEmpty {
                Section {
                    ForEach(itinerary.legs) { leg in
                        NavigationLink(value: ExpeditionRoute.stop(leg.shop.id)) { StopRow(leg: leg) }
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button(leg.stop.visited ? LocalizedStringKey("stop.notVisited") : "stop.visited") {
                                    toggleVisited(leg)
                                }
                                    .tint(Palette.done)
                            }
                            .swipeActions(edge: .trailing) {
                                Button("stop.remove") { remove(leg) }.tint(.red)
                            }
                    }
                    .onMove { source, destination in
                        failure = model.plan(Itinerary.moving(model.runStops, from: source, to: destination))
                    }
                } header: {
                    SectionText("expedition.run")
                } footer: {
                    if !itinerary.unassigned.isEmpty {
                        SectionText("expedition.unassigned \(itinerary.unassigned.count)")
                    }
                }
                .listRowBackground(Palette.surface)
            }
            Section {
                Button { adding = true } label: { Label("expedition.addStop", systemImage: "plus") }
                    .disabled(!model.canPlan || itinerary.legs.count >= 20)
            }
            .listRowBackground(Palette.surface)
            if !saved.isEmpty {
                Section(titled: "expedition.saved") {
                    ForEach(saved) { shop in
                        Button { editing = shop } label: { ShopLabel(shop: shop) }
                            .swipeActions(edge: .trailing) {
                                Button("shop.delete") { deleting = shop }.tint(.red)
                            }
                    }
                }
                .listRowBackground(Palette.surface)
            }
        }
        .screenBackground()
        .overlay {
            if itinerary.legs.isEmpty, model.shops.isEmpty {
                ContentUnavailableView {
                    Label("expedition.empty", systemImage: "map")
                } description: {
                    Text(model.canPlan ? LocalizedStringKey("expedition.empty.detail") : "expedition.unsupported")
                } actions: {
                    Button("shop.new") { creating = true }
                        .buttonStyle(.fittedPrimary)
                        .disabled(!model.canPlan)
                }
            }
        }
        .navigationTitle("expedition.title")
        .toolbar {
            if itinerary.legs.count > 1 { EditButton() }
        }
        .bottomActions {
            if let next = itinerary.next {
                NavigateMenu(shop: next.shop, title: "expedition.navigateNext")
            }
        }
        .sheet(isPresented: $adding) { AddStopSheet(model: model) }
        .sheet(isPresented: $creating) { ShopEditor(model: model, addToRun: true) }
        .sheet(item: $editing) { ShopEditor(model: model, shop: $0) }
        .confirmationDialog("shop.delete.title", item: $deleting, titleVisibility: .visible) { shop in
            Button("shop.delete", role: .destructive) { failure = model.delete(shop) }
        } message: { shop in
            Text("shop.delete.message \(shop.name)")
        }
    }

    private func toggleVisited(_ leg: Itinerary.Leg) {
        failure = model.plan(model.runStops.map { stop in
            var stop = stop
            if stop.shopID == leg.shop.id { stop.visited.toggle() }
            return stop
        })
    }

    private func remove(_ leg: Itinerary.Leg) {
        failure = model.plan(model.runStops.filter { $0.shopID != leg.shop.id })
    }
}

private struct StopRow: View {
    let leg: Itinerary.Leg

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.row) {
            Group {
                if leg.stop.visited {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.done)
                        .accessibilityLabel(Text("stop.visited.label"))
                } else {
                    Text(leg.number, format: .number)
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(Palette.action)
                        .accessibilityLabel(Text("stop.number \(leg.number)"))
                }
            }
            .frame(minWidth: 24)
            VStack(alignment: .leading, spacing: Space.tight) {
                Text(leg.shop.name).font(.headline).foregroundStyle(leg.stop.visited ? Palette.secondary : Palette.text)
                if !leg.shop.address.isEmpty {
                    Text(leg.shop.address).font(.subheadline).foregroundStyle(Palette.secondary).lineLimit(2)
                }
                StopCount(leg: leg).font(.footnote)
            }
        }
        .padding(.vertical, Space.tight)
    }
}

private struct StopCount: View {
    let leg: Itinerary.Leg

    var body: some View {
        if !leg.toBuy.isEmpty {
            Text("stop.toBuy \(leg.toBuy.count)").foregroundStyle(Palette.action)
        } else if !leg.covered.isEmpty {
            Label("stop.covered", systemImage: "checkmark").labelStyle(.inline).foregroundStyle(Palette.done)
        } else {
            Text("stop.noParts").foregroundStyle(Palette.secondary)
        }
    }
}

struct ShopLabel: View {
    let shop: Shop

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(shop.name).font(.headline).foregroundStyle(Palette.text)
            if !shop.address.isEmpty {
                Text(shop.address).font(.subheadline).foregroundStyle(Palette.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Hands one destination to the engineer's map app. The cached stop stays here either way.
struct NavigateMenu: View {
    let shop: Shop
    let title: LocalizedStringKey
    var prominent = true
    @Environment(\.openURL) private var openURL
    @State private var copied = false

    var body: some View {
        let menu = Menu {
            Button("navigate.apple", systemImage: "map") { openInAppleMaps() }
            Button("navigate.google", systemImage: "globe") { openURL(shop.googleMapsURL) }
            if !shop.address.isEmpty {
                Button(copied ? LocalizedStringKey("navigate.copied") : "navigate.copy", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = shop.address
                    copied = true
                }
            }
        } label: {
            Label(title, systemImage: "arrow.triangle.turn.up.right.diamond")
                .frame(maxWidth: .infinity)
        }
        if prominent { menu.buttonStyle(.primary) } else { menu.buttonStyle(.secondary) }
    }

    private func openInAppleMaps() {
        guard let latitude = shop.latitude, let longitude = shop.longitude else {
            openURL(shop.appleMapsURL)
            return
        }
        let item: MKMapItem
        if #available(iOS 26, *) {
            item = MKMapItem(location: CLLocation(latitude: latitude, longitude: longitude), address: nil)
        } else {
            item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: latitude,
                                                                                      longitude: longitude)))
        }
        item.name = shop.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
    }
}

/// One stop: where it is, what to get there, and the way to the counter.
struct StopView: View {
    let model: AppModel
    let shopID: UUID
    @State private var recording: PartStatus?
    @State private var assigning = false
    @State private var editing: Shop?
    @State private var reminding: Shop?
    @State private var failure: LocalizedStringResource?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let leg = model.itinerary.leg(shopID) {
            List {
                Section {
                    VStack(alignment: .leading, spacing: Space.tight) {
                        Text("stop.number \(leg.number)").font(.subheadline).foregroundStyle(Palette.secondary)
                        Text(leg.shop.name).font(.title2.weight(.semibold)).foregroundStyle(Palette.text)
                        if !leg.shop.address.isEmpty {
                            Text(leg.shop.address).foregroundStyle(Palette.secondary).textSelection(.enabled)
                        }
                        if !leg.shop.note.isEmpty {
                            Text(leg.shop.note).font(.footnote).foregroundStyle(Palette.secondary)
                        }
                        if leg.stop.visited {
                            Label("stop.visited.label", systemImage: "checkmark.circle.fill")
                                .labelStyle(.inline).font(.subheadline).foregroundStyle(Palette.done)
                        }
                        if model.reminderShop?.id == shopID {
                            Label("reminder.on", systemImage: "location.circle")
                                .labelStyle(.inline).font(.footnote).foregroundStyle(Palette.secondary)
                        }
                        // Arriving from a reminder, the cached list may be old.
                        SyncLine(status: model.syncStatus, syncedAt: model.syncedAt, pending: model.unsentCount)
                            .padding(.top, Space.tight)
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                if let failure { ErrorLabel(message: failure).listRowBackground(Color.clear) }
                if let error = model.error { ErrorLabel(message: error) }
                if !leg.toBuy.isEmpty {
                    Section(titled: "stop.toBuy.title") {
                        ForEach(leg.toBuy) { RunRow(status: $0, model: model, recording: $recording) }
                    }
                }
                if !leg.covered.isEmpty {
                    Section(titled: "run.covered") {
                        ForEach(leg.covered) { RunRow(status: $0, model: model, recording: $recording) }
                    }
                }
                Section {
                    Button { assigning = true } label: { Label("stop.assign", systemImage: "checklist") }
                        .disabled(!model.canPlan)
                } footer: {
                    if leg.toBuy.isEmpty, leg.covered.isEmpty { SectionText("stop.assign.hint") }
                }
                .listRowBackground(Palette.surface)
            }
            .screenBackground()
            .navigationTitle(leg.shop.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Menu {
                    Button(leg.stop.visited ? LocalizedStringKey("stop.notVisited") : "stop.visited",
                           systemImage: leg.stop.visited ? "arrow.uturn.backward" : "checkmark") { toggleVisited() }
                    Button("shop.edit", systemImage: "pencil") { editing = leg.shop }
                    if leg.shop.hasLocation {
                        Button("reminder.action", systemImage: "location.circle") { reminding = leg.shop }
                    }
                    Button("stop.remove", systemImage: "minus.circle", role: .destructive) {
                        failure = model.plan(model.runStops.filter { $0.shopID != shopID })
                        if failure == nil { dismiss() }
                    }
                } label: {
                    Label("common.more", systemImage: "ellipsis.circle")
                }
                .disabled(!model.canPlan)
            }
            // The outer bar stays anchored while Undo appears above it.
            .safeAreaInset(edge: .bottom) { UndoBar(model: model) }
            .bottomActions {
                NavigateMenu(shop: leg.shop, title: "navigate.title")
                if !leg.stop.visited {
                    Button("stop.visited") { toggleVisited() }.buttonStyle(.secondary).disabled(!model.canPlan)
                }
            }
            .sheet(item: $recording) { PurchaseSheet(model: model, status: $0) }
            .sheet(isPresented: $assigning) { AssignPartsSheet(model: model, shopID: shopID) }
            .sheet(item: $editing) { ShopEditor(model: model, shop: $0) }
            .sheet(item: $reminding) { ReminderSheet(model: model, shop: $0) }
            .refreshable { await model.sync() }
        } else {
            ContentUnavailableView("stop.missing", systemImage: "mappin.slash")
        }
    }

    private func toggleVisited() {
        failure = model.plan(model.runStops.map { stop in
            var stop = stop
            if stop.shopID == shopID { stop.visited.toggle() }
            return stop
        })
    }
}

/// Chooses what to get at one stop. A part bought here leaves any other stop.
struct AssignPartsSheet: View {
    let model: AppModel
    let shopID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Part.ID> = []
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let itinerary = model.itinerary
        let here = Set(itinerary.leg(shopID)?.stop.partIDs ?? [])
        let candidates = model.parts.filter { $0.remaining > 0 || here.contains($0.id) }
        NavigationStack {
            List {
                if let failure { ErrorLabel(message: failure).listRowBackground(Color.clear) }
                ForEach(candidates) { status in
                    let elsewhere = itinerary.stop(of: status.id).flatMap { $0.shop.id == shopID ? nil : $0.shop.name }
                    Button {
                        if selected.contains(status.id) { selected.remove(status.id) } else { selected.insert(status.id) }
                    } label: {
                        HStack(spacing: Space.row) {
                            Image(systemName: selected.contains(status.id) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(Palette.action)
                                .accessibilityHidden(true)
                            PartLabel(code: status.part.code, name: status.part.name,
                                      detail: detail(status, elsewhere: elsewhere))
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected.contains(status.id) ? .isSelected : [])
                }
                .listRowBackground(Palette.surface)
            }
            .screenBackground()
            .overlay {
                if candidates.isEmpty { ContentUnavailableView("stop.assign.none", systemImage: "checkmark.circle") }
            }
            .navigationTitle("stop.assign")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("stop.assign.save") {
                        failure = model.plan(Itinerary.assigning(selected, to: shopID, in: model.runStops))
                        if failure == nil { dismiss() }
                    }
                    .disabled(selected == here)
                }
            }
            .onAppear { selected = here }
        }
    }

    private func detail(_ status: PartStatus, elsewhere: String?) -> String? {
        if let elsewhere { return String(localized: "stop.atOther \(elsewhere)") }
        return status.remaining > 0 ? String(localized: "run.remaining \(status.remaining)") : nil
    }
}

/// Adds a saved shop to the end of the run, or a new one.
private struct AddStopSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let planned = Set(model.runStops.map(\.shopID))
        let available = model.shops.filter { !planned.contains($0.id) }
        NavigationStack {
            List {
                if let failure { ErrorLabel(message: failure).listRowBackground(Color.clear) }
                Section {
                    Button { creating = true } label: { Label("shop.new", systemImage: "plus") }
                }
                .listRowBackground(Palette.surface)
                if !available.isEmpty {
                    Section(titled: "expedition.saved") {
                        ForEach(available) { shop in
                            Button {
                                failure = model.plan(model.runStops + [RunStop(shopID: shop.id)])
                                if failure == nil { dismiss() }
                            } label: { ShopLabel(shop: shop) }
                        }
                    }
                    .listRowBackground(Palette.surface)
                }
            }
            .sheetBackground()
            .navigationTitle("expedition.addStop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
            }
            .sheet(isPresented: $creating, onDismiss: {
                if Set(model.runStops.map(\.shopID)) != planned { dismiss() }
            }) {
                ShopEditor(model: model, addToRun: true)
            }
        }
        .sheetHeight()
    }
}

/// Finds places with Apple Maps. Typing needs no location permission.
@MainActor
@Observable
final class ShopSearch: NSObject, MKLocalSearchCompleterDelegate {
    var results: [MKLocalSearchCompletion] = []
    var failed = false
    @ObservationIgnored private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.pointOfInterest, .address]
    }

    func search(_ text: String) {
        failed = false
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            completer.cancel()
            results = []
        } else {
            completer.queryFragment = text
        }
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated { results = Array(completer.results.prefix(6)) }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            results = []
            failed = true
        }
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> (name: String, address: String, latitude: Double, longitude: Double)? {
        guard let item = try? await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start()
            .mapItems.first else { return nil }
        let name = item.name ?? completion.title
        if #available(iOS 26, *) {
            let coordinate = item.location.coordinate
            return (name, item.address?.fullAddress ?? completion.subtitle, coordinate.latitude, coordinate.longitude)
        } else {
            let coordinate = item.placemark.coordinate
            return (name, item.placemark.title ?? completion.subtitle, coordinate.latitude, coordinate.longitude)
        }
    }
}

/// Creates or edits a saved shop. Search fills the fields; they stay editable, and work offline without it.
struct ShopEditor: View {
    let model: AppModel
    var shop: Shop?
    var addToRun = false
    @Environment(\.dismiss) private var dismiss
    @State private var search = ShopSearch()
    @State private var query = ""
    @State private var name = ""
    @State private var address = ""
    @State private var note = ""
    @State private var location: (Double, Double)?
    @State private var failure: LocalizedStringResource?
    @State private var loaded = false
    @State private var reminding: Shop?

    var body: some View {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            Form {
                Section {
                    TextField("shop.search", text: $query)
                        .textInputAutocapitalization(.words)
                        .onChange(of: query) { _, text in search.search(text) }
                    ForEach(search.results, id: \.self) { result in
                        Button {
                            Task {
                                if let place = await search.resolve(result) {
                                    name = place.name
                                    address = place.address
                                    location = (place.latitude, place.longitude)
                                    query = ""
                                } else {
                                    failure = "shop.search.failed"
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.title).foregroundStyle(Palette.text)
                                if !result.subtitle.isEmpty {
                                    Text(result.subtitle).font(.footnote).foregroundStyle(Palette.secondary)
                                }
                            }
                        }
                    }
                    if search.failed { ErrorLabel(message: "shop.search.failed") }
                } footer: {
                    SectionText("shop.search.footer")
                }
                .listRowBackground(Palette.surface)
                Section {
                    LabeledContent("shop.name") {
                        TextField("shop.name", text: $name).multilineTextAlignment(.trailing)
                    }
                    VStack(alignment: .leading, spacing: Space.tight) {
                        Text("shop.address").font(.subheadline).foregroundStyle(Palette.secondary)
                        TextField("shop.address.placeholder", text: $address, axis: .vertical).lineLimit(1...4)
                    }
                    VStack(alignment: .leading, spacing: Space.tight) {
                        Text("shop.note").font(.subheadline).foregroundStyle(Palette.secondary)
                        TextField("shop.note.placeholder", text: $note, axis: .vertical).lineLimit(1...4)
                    }
                    if location != nil {
                        HStack {
                            Label("shop.located", systemImage: "mappin.and.ellipse").labelStyle(.inline)
                                .foregroundStyle(Palette.done)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("shop.forget") { location = nil }.buttonStyle(.row)
                        }
                    }
                    if let failure { ErrorLabel(message: failure) }
                } footer: {
                    if location == nil { SectionText("shop.noLocation") }
                }
                .listRowBackground(Palette.surface)
                if let shop, shop.hasLocation {
                    Section {
                        Button { reminding = shop } label: { Label("reminder.action", systemImage: "location.circle") }
                    }
                    .listRowBackground(Palette.surface)
                }
            }
            .sheet(item: $reminding) { ReminderSheet(model: model, shop: $0) }
            .sheetBackground()
            .navigationTitle(shop == nil ? LocalizedStringKey("shop.new") : "shop.edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("shop.save") { save(clean) }
                        .disabled(!(1...100).contains(clean.unicodeScalars.count) || address.count > 300 || note.count > 500)
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                if let shop {
                    name = shop.name
                    address = shop.address
                    note = shop.note
                    if let latitude = shop.latitude, let longitude = shop.longitude { location = (latitude, longitude) }
                }
            }
        }
    }

    private func save(_ clean: String) {
        let saved = Shop(id: shop?.id ?? UUID(), name: clean,
                         address: address.trimmingCharacters(in: .whitespacesAndNewlines),
                         latitude: location?.0, longitude: location?.1,
                         note: note.trimmingCharacters(in: .whitespacesAndNewlines))
        failure = model.save(saved)
        if failure == nil, addToRun, model.runStops.count < 20 {
            failure = model.plan(model.runStops + [RunStop(shopID: saved.id)])
        }
        if failure == nil { dismiss() }
    }
}

/// The next unvisited stop, at the top of Run. Two rows, so the link and the menu never share a tap.
struct NextStopSection: View {
    let leg: Itinerary.Leg

    var body: some View {
        Section {
            NavigationLink(value: ExpeditionRoute.stop(leg.shop.id)) {
                VStack(alignment: .leading, spacing: Space.tight) {
                    Text("stop.next \(leg.number)").font(.subheadline).foregroundStyle(Palette.secondary)
                    Text(leg.shop.name).font(.title3.weight(.semibold)).foregroundStyle(Palette.text)
                    if !leg.shop.address.isEmpty {
                        Text(leg.shop.address).font(.subheadline).foregroundStyle(Palette.secondary).lineLimit(2)
                    }
                    StopCount(leg: leg).font(.subheadline)
                }
                .padding(.vertical, Space.tight)
            }
            .listRowSeparator(.hidden)
            NavigateMenu(shop: leg.shop, title: "navigate.title", prominent: false)
                .listRowSeparator(.hidden)
        }
        .listRowBackground(Palette.surface)
    }
}

#if DEBUG
#Preview("Expedition") { NavigationStack { ExpeditionView(model: .expeditionPreview) } }
#Preview("No shops") { NavigationStack { ExpeditionView(model: .inventoryPreview) } }
#Preview("Stop") {
    let model = AppModel.expeditionPreview
    NavigationStack { StopView(model: model, shopID: model.itinerary.legs[0].shop.id) }
}
#Preview("New shop") { ShopEditor(model: .expeditionPreview, addToRun: true) }
#endif
