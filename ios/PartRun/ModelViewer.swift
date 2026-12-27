import RealityKit
import SwiftUI

/// The project's assembled model in 3D. A step or plate opens it with its parts pointed out.
struct ModelViewer: View {
    let model: AppModel
    let shop: Workshop
    var start: ModelFocus?
    @State private var stage: ModelStage?
    @State private var failure: LocalizedStringResource?
    @State private var attempt = 0

    private struct Request: Equatable {
        let sha: String?
        let attempt: Int
    }

    var body: some View {
        Group {
            if shop.build.model == nil {
                ContentUnavailableView("model.empty", systemImage: "cube", description: Text("model.empty.detail"))
            } else if let stage, stage.loaded.sha == shop.build.model?.sha256 {
                ModelScreen(model: model, shop: shop, stage: stage, start: start)
                    // A new model starts over.
                    .id(stage.loaded.sha)
            } else if let failure {
                ContentUnavailableView {
                    Label("model.failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("model.retry") { attempt += 1 }
                        .buttonStyle(.primary)
                        .fixedSize(horizontal: true, vertical: false)
                }
            } else {
                ProgressView("model.loading")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
        .task(id: Request(sha: shop.build.model?.sha256, attempt: attempt)) { await load() }
    }

    private func load() async {
        guard let sha = shop.build.model?.sha256, stage?.loaded.sha != sha else { return }
        failure = nil
        do {
            let loaded = try await model.loadModel(shop.build)
            guard !Task.isCancelled else { return }
            stage = ModelStage(loaded)
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case is URLError: failure = "model.offline"
            case PartRunError.unauthorized: failure = "error.session"
            case is ModelBundle.Issue: failure = "model.damaged"
            case PartRunError.refused("model_not_stored"): failure = "model.notStored"
            default: failure = "error.connection"
            }
        }
    }
}

private struct ModelScreen: View {
    let model: AppModel
    let shop: Workshop
    let stage: ModelStage
    @State private var view: ModelView
    @State private var focus: ModelFocus?
    @State private var listing = false
    @State private var panelHeight: CGFloat = 0
    @State private var parts: ModelParts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private struct Presentation: Equatable {
        let exploded: Bool
        let looks: [ModelParts.Look?]
        let dark: Bool
    }

    /// `start` counts once. After that the engineer chooses what to look at.
    init(model: AppModel, shop: Workshop, stage: ModelStage, start: ModelFocus?) {
        self.model = model
        self.shop = shop
        self.stage = stage
        _focus = State(initialValue: start)
        _view = State(initialValue: Self.view(for: start, in: shop))
        _parts = State(initialValue: ModelParts(stage.loaded.bundle, shop: shop, catalog: model.parts.map(\.part)))
    }

    private static func view(for focus: ModelFocus?, in shop: Workshop) -> ModelView {
        guard case .step(let id) = focus, let step = shop.build.plan.steps.first(where: { $0.id == id }) else { return .assembled }
        return ModelView(rawValue: step.view) ?? .assembled
    }

    var body: some View {
        let bundle = stage.loaded.bundle
        let chosen = parts.pieces(focus, in: shop)
        let looks = parts.looks(bundle, view: view, focus: chosen)
        let presentation = Presentation(exploded: view == .exploded, looks: looks, dark: colorScheme == .dark)
        RealityView { content in
            content.camera = .virtual
            content.add(stage.root)
        }
        .onChange(of: model.parts) { _, updated in
            parts = ModelParts(bundle, shop: shop, catalog: updated.map(\.part))
        }
        .onChange(of: shop) { _, updated in
            parts = ModelParts(bundle, shop: updated, catalog: model.parts.map(\.part))
        }
        .gesture(SpatialTapGesture().onEnded { tap in
            let hit = stage.piece(at: tap.location, looks: looks, exploded: view == .exploded)
            // Pointing something out never moves the camera under the engineer's finger.
            stage.moved = true
            focus = hit.map { i in parts.bundleParts[i].map(ModelFocus.part) ?? .piece(i) }
        })
        .gesture(ModelPan(fingers: 1) { stage.turn($0) })
        .gesture(ModelPan(fingers: 2) { stage.slide($0) })
        .gesture(ModelPinch { stage.zoom($0) })
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            stage.size = size
            if !stage.moved { frame(chosen) }
        }
        .onChange(of: panelHeight) { if !stage.moved { frame(chosen) } }
        .onChange(of: presentation, initial: true) { old, new in
            let moving = old.exploded != new.exploded
            stage.update(new.looks, dark: new.dark, exploded: new.exploded, duration: moving ? pace : 0)
            if moving && !stage.moved { frame(chosen, duration: pace) }
        }
        .modelAccessibility(stage: stage, name: shop.project, pieces: bundle.pieces.count, pace: pace)
        .overlay(alignment: .topTrailing) {
            ModelOverlayStack {
                RoundButton(title: "model.parts", image: "list.bullet", identifier: "modelParts") { listing = true }
                RoundButton(title: "model.reset", image: "arrow.counterclockwise", identifier: "modelReset") {
                    stage.camera.yaw = OrbitCamera().yaw
                    stage.camera.pitch = OrbitCamera().pitch
                    frame(chosen, duration: pace)
                }
            }
            .padding(Space.row)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: Space.row) {
                if let focus {
                    FocusCard(model: model, shop: shop, bundle: bundle, focus: focus, found: !chosen.isEmpty, go: show) {
                        self.focus = nil
                    }
                } else if !parts.waiting.isEmpty {
                    Button {
                        if let i = parts.waiting.sorted().first {
                            show(parts.bundleParts[i].map(ModelFocus.part) ?? .piece(i))
                        }
                    } label: {
                        Text("model.waiting \(parts.waiting.count)")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Palette.text)
                            .padding(.horizontal, Space.row)
                            .padding(.vertical, 6)
                            .glassPill(interactive: false)
                            .frame(minHeight: Space.touch)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("model.focusWaiting"))
                }
                Picker("model.view", selection: $view) {
                    Text("model.assembled").tag(ModelView.assembled)
                    Text("model.exploded").tag(ModelView.exploded)
                    Text("model.inside").tag(ModelView.internals)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("modelView")
            }
            .padding(Space.row)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
        }
        .sheet(isPresented: $listing) {
            ModelPartList(bundle: bundle, parts: parts, model: model, focus: focus) { show($0) }
        }
    }

    private var pace: TimeInterval { reduceMotion ? 0 : 0.45 }

    /// Points something out and brings it into view.
    private func show(_ next: ModelFocus) {
        focus = next
        if case .step = next {
            let wasExploded = view == .exploded
            view = Self.view(for: next, in: shop)
            if wasExploded != (view == .exploded) {
                // The presentation change will frame this step once.
                stage.moved = false
                return
            }
        }
        frame(parts.pieces(next, in: shop), duration: pace)
    }

    private func frame(_ pieces: Set<Int>, duration: TimeInterval = 0) {
        let bounds = pieces.isEmpty
            ? (view == .exploded ? stage.explodedBounds : stage.assembledBounds)
            : stage.loaded.bundle.bounds(of: pieces, exploded: view == .exploded)
        stage.frame(bounds, covered: panelHeight, duration: duration)
    }
}

extension ModelStage {
    func turn(_ by: CGPoint) {
        moved = true
        camera.orbit(x: Float(by.x), y: Float(by.y), height: Float(size.height))
        aim()
    }

    func slide(_ by: CGPoint) {
        moved = true
        camera.pan(x: Float(by.x), y: Float(by.y), height: Float(size.height))
        aim()
    }

    func zoom(_ by: CGFloat, duration: TimeInterval = 0) {
        moved = true
        camera.zoom(by: Float(by))
        aim(duration: duration)
    }

    func frame(_ bounds: ModelBounds, covered: CGFloat, duration: TimeInterval) {
        guard size.width > 0, size.height > 0 else { return }
        moved = false
        camera.frame(bounds, aspect: Float(size.width / size.height), covered: Float(covered / size.height))
        aim(duration: duration)
    }
}

// MARK: Controls

private struct ModelOverlayStack<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: Space.row) {
                VStack(spacing: Space.row) { content }
            }
        } else {
            VStack(spacing: Space.row) { content }
        }
    }
}

private struct RoundButton: View {
    let title: LocalizedStringKey
    let image: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: image)
                .labelStyle(.iconOnly)
                .font(.title3)
                .foregroundStyle(Palette.action)
                .frame(width: Space.touch, height: Space.touch)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassCircle(interactive: true)
        .accessibilityIdentifier(identifier)
    }
}

private extension View {
    /// Everything a drag or pinch does, for VoiceOver, Switch Control and Voice Control.
    func modelAccessibility(stage: ModelStage, name: String, pieces: Int, pace: TimeInterval) -> some View {
        func turn(_ x: CGFloat, _ y: CGFloat) {
            stage.moved = true
            stage.camera.orbit(x: Float(x), y: Float(y), height: 1)
            stage.aim(duration: pace)
        }
        return accessibilityElement()
            .accessibilityLabel(Text("model.label \(name) \(pieces)"))
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("modelCanvas")
            .accessibilityAction(named: Text("model.turnLeft")) { turn(-0.2, 0) }
            .accessibilityAction(named: Text("model.turnRight")) { turn(0.2, 0) }
            .accessibilityAction(named: Text("model.tiltUp")) { turn(0, 0.12) }
            .accessibilityAction(named: Text("model.tiltDown")) { turn(0, -0.12) }
            .accessibilityAction(named: Text("model.zoomIn")) { stage.zoom(1.4, duration: pace) }
            .accessibilityAction(named: Text("model.zoomOut")) { stage.zoom(1 / 1.4, duration: pace) }
    }
}

/// Moves of a set number of fingers. SwiftUI's own drag can't tell one finger from two.
private struct ModelPan: UIGestureRecognizerRepresentable {
    let fingers: Int
    let moved: (CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Together { Together() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.minimumNumberOfTouches = fingers
        pan.maximumNumberOfTouches = fingers
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard pan.state == .began || pan.state == .changed else { return }
        moved(pan.translation(in: pan.view))
        pan.setTranslation(.zero, in: pan.view)
    }
}

private struct ModelPinch: UIGestureRecognizerRepresentable {
    let scaled: (CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Together { Together() }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let pinch = UIPinchGestureRecognizer()
        pinch.delegate = context.coordinator
        return pinch
    }

    func handleUIGestureRecognizerAction(_ pinch: UIPinchGestureRecognizer, context: Context) {
        guard pinch.state == .began || pinch.state == .changed else { return }
        scaled(pinch.scale)
        pinch.scale = 1
    }
}

/// Lets a pinch and a two-finger move happen at once, but leaves the edge swipe back to the system.
private final class Together: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ one: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other.delegate is Together
    }
}

// MARK: Cards

/// What the model points out: a step to follow, a plate, or one part.
private struct FocusCard: View {
    let model: AppModel
    let shop: Workshop
    let bundle: ModelBundle
    let focus: ModelFocus
    /// False when the model has none of the parts.
    let found: Bool
    let go: (ModelFocus) -> Void
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Space.row) {
            VStack(alignment: .leading, spacing: Space.row) {
                switch focus {
                case .step(let id): StepCard(model: model, shop: shop, id: id, go: go)
                case .plate(let id):
                    if let plate = shop.build.plan.plates.first(where: { $0.id == id }) {
                        CardText(title: Text(plate.name), detail: Text(plate.material))
                    }
                case .part(let id):
                    if let part = model.part(id)?.part { PartCard(part: part, shop: shop) }
                case .piece(let i):
                    CardText(title: Text(bundle.pieces[i].name), detail: Text("model.reference"))
                }
                if !found { Text("model.notInModel").font(.footnote).foregroundStyle(Palette.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Palette.secondary)
                    .frame(width: Space.touch, height: Space.touch)
                    .contentShape(.rect)
            }
            .accessibilityLabel(Text("model.clear"))
            .accessibilityIdentifier("modelClear")
        }
        .padding([.leading, .vertical], Space.row)
        .background(Palette.surface, in: .rect(cornerRadius: Space.corner))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("modelCard")
    }
}

private struct CardText: View {
    let title: Text
    let detail: Text?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            title.font(.headline).foregroundStyle(Palette.text)
            if let detail { detail.font(.subheadline).foregroundStyle(Palette.secondary) }
        }
    }
}

private struct PartCard: View {
    let part: Part
    let shop: Workshop

    var body: some View {
        let line = part.requirements.first { $0.project == shop.project }
        let spec = shop.spec(part.id)
        let plate = shop.build.plan.plates.first { !$0.trial && $0.items.contains { $0.partID == part.id } }
        CardText(title: Text(part.name), detail: Text(part.code))
        if let line {
            let have = min(line.quantity, line.held)
            Label {
                part.isPrinted ? Text("model.printed \(have) \(line.quantity)") : Text("model.inHand \(have) \(line.quantity)")
            } icon: {
                Image(systemName: have == line.quantity ? "checkmark" : "circle.dotted")
            }
            .labelStyle(.inline)
            .font(.subheadline)
            .foregroundStyle(have == line.quantity ? Palette.done : Palette.attention)
        }
        if let plate {
            Text("model.onPlate \(plate.name) \(spec?.material ?? plate.material)")
                .font(.footnote).foregroundStyle(Palette.secondary)
        }
        if let notes = spec?.notes, !notes.isEmpty {
            Text(notes).font(.footnote).foregroundStyle(Palette.secondary).lineLimit(3)
        }
        NavigationLink("model.openPart", value: BuildRoute.part(part.id))
            .font(.subheadline)
            .frame(minHeight: Space.touch)
            .accessibilityIdentifier("modelOpenPart")
    }
}

/// Follow the assembly without leaving the model.
private struct StepCard: View {
    let model: AppModel
    let shop: Workshop
    let id: String
    let go: (ModelFocus) -> Void
    @State private var failure: LocalizedStringResource?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            if let i = shop.steps.firstIndex(where: { $0.id == id }) {
                let status = shop.steps[i]
                VStack(alignment: .leading, spacing: Space.tight) {
                    Text("model.step \(i + 1) \(shop.steps.count)")
                        .font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary)
                    Text(status.step.title).font(.headline).foregroundStyle(Palette.text)
                    if !status.step.detail.isEmpty {
                        Text(status.step.detail).font(.subheadline).foregroundStyle(Palette.secondary).lineLimit(3)
                    }
                }
                if let failure { ErrorLabel(message: failure) }
                HStack(spacing: Space.row) {
                    move("model.previous", "chevron.left", to: i - 1)
                    move("model.next", "chevron.right", to: i + 1)
                    Button {
                        failure = model.enqueue(LedgerCommand(type: .markStep, projectID: shop.build.projectID, step: id,
                                                              done: !status.progress.done), label: status.step.title)
                    } label: {
                        Label(status.progress.done ? LocalizedStringKey("model.stepDone") : "model.markDone",
                              systemImage: status.progress.done ? "checkmark.circle.fill" : "circle")
                            .labelStyle(.inline)
                            .frame(minHeight: Space.touch)
                            .contentShape(.rect)
                    }
                    .foregroundStyle(status.progress.done ? Palette.done : Palette.action)
                    .accessibilityIdentifier("modelStepDone")
                }
                .buttonStyle(.borderless)
            } else {
                Text("build.step.missing").font(.headline)
            }
        }
    }

    private func move(_ title: LocalizedStringKey, _ image: String, to i: Int) -> some View {
        Button { go(.step(shop.steps[i].id)) } label: {
            Label(title, systemImage: image)
                .labelStyle(.iconOnly)
                .frame(width: Space.touch, height: Space.touch)
                .background(Palette.actionSoft, in: .circle)
        }
        .disabled(!shop.steps.indices.contains(i))
        .accessibilityIdentifier(image == "chevron.left" ? "modelPrevious" : "modelNext")
    }
}

/// Every part in the model by name, so finding one never depends on hitting it.
private struct ModelPartList: View {
    let bundle: ModelBundle
    let parts: ModelParts
    let model: AppModel
    let focus: ModelFocus?
    let choose: (ModelFocus) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private struct Row: Identifiable {
        let id: ModelFocus
        let title: String
        let detail: String
        var copies: Int
    }

    private var rows: [Row] {
        var seen: [String: Int] = [:], rows: [Row] = []
        for (i, piece) in bundle.pieces.enumerated() {
            let part = parts.bundleParts[i].flatMap { model.part($0)?.part }
            let key = part?.id ?? "piece " + piece.name
            if let known = seen[key] { rows[known].copies += 1; continue }
            seen[key] = rows.count
            rows.append(part.map { Row(id: .part($0.id), title: $0.name, detail: $0.code, copies: 1) }
                        ?? Row(id: .piece(i), title: piece.name, detail: "", copies: 1))
        }
        let search = query.trimmingCharacters(in: .whitespaces)
        return rows.filter { search.isEmpty || $0.title.localizedStandardContains(search) || $0.detail.localizedStandardContains(search) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        let rows = rows
        NavigationStack {
            List(rows) { row in
                Button {
                    choose(row.id)
                    dismiss()
                } label: {
                    HStack(spacing: Space.row) {
                        CardText(title: Text(row.title), detail: row.detail.isEmpty ? nil : Text(row.detail))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if row.copies > 1 {
                            Text("model.copies \(row.copies)").monospacedDigit().foregroundStyle(Palette.secondary)
                        }
                        if row.id == focus { Image(systemName: "checkmark").foregroundStyle(Palette.action) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(row.id == focus ? .isSelected : [])
                .listRowBackground(Palette.surface)
            }
            .sheetBackground()
            .overlay { if rows.isEmpty { ContentUnavailableView.search(text: query) } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("model.parts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.close", systemImage: "xmark") { dismiss() } }
            }
        }
        .sheetHeight()
    }
}
