import SwiftUI

/// Steps and parts both go by strings, so they get their own route type.
enum BuildRoute: Hashable { case step(UUID, String), part(Part.ID), model(UUID, ModelFocus) }

extension View {
    /// What a project's Print, Assemble and Model pages open.
    func buildDestinations(_ model: AppModel) -> some View {
        navigationDestination(for: BuildRoute.self) { route in
            switch route {
            case .step(let project, let step):
                // By project: two builds can use the same step ID.
                if let shop = model.workshop(project), let status = shop.steps.first(where: { $0.id == step }) {
                    StepDetail(model: model, shop: shop, status: status)
                } else {
                    // The plan was replaced, or its project deleted, while the step was open.
                    ContentUnavailableView("build.step.missing", systemImage: "questionmark.folder")
                        .background(Palette.background)
                }
            case .part(let id):
                PartDetail(partID: id, model: model)
            case .model(let project, let focus):
                if let shop = model.workshop(project) {
                    ModelViewer(model: model, shop: shop, start: focus)
                        .navigationTitle(shop.project)
                        .navigationBarTitleDisplayMode(.inline)
                } else {
                    ContentUnavailableView("projects.missing", systemImage: "questionmark.folder")
                        .background(Palette.background)
                }
            }
        }
    }
}

extension AppModel {
    func workshop(_ project: UUID?) -> Workshop? { workshops.first { $0.build.projectID == project } }
}

// MARK: Print

/// What to print, plate by plate.
struct PrintQueue: View {
    let model: AppModel
    let shop: Workshop
    @Binding var failure: LocalizedStringResource?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: Space.row) {
                Text("build.printed \(shop.printed.printed) \(shop.printed.need)")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Palette.text)
                ProgressCapsule(completed: shop.printed.printed, total: max(1, shop.printed.need))
                    .accessibilityHidden(true)
                if shop.printed.printing > 0 {
                    Label("build.printingNow \(shop.printed.printing)", systemImage: "printer")
                        .labelStyle(.inline)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Palette.attention)
                        .symbolEffect(.pulse, value: shop.printed.printing)
                }
                if shop.gramsLeft > 0 || shop.minutesLeft > 0 {
                    Text("build.left \(formatGrams(shop.gramsLeft)) \(formatDuration(shop.minutesLeft))")
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
                if !shop.build.plan.notes.isEmpty {
                    Text(shop.build.plan.notes).font(.footnote).foregroundStyle(Palette.secondary)
                }
                if let author = shop.build.author {
                    Text("build.planBy \(author) \(shop.build.revision)").font(.footnote).foregroundStyle(Palette.secondary)
                }
            }
            .padding(.vertical, Space.tight)
        }
        .listRowBackground(Palette.surface)
        if shop.plates.isEmpty, shop.loose.isEmpty {
            Text("build.noPlates").foregroundStyle(Palette.secondary).listRowBackground(Color.clear)
        }
        ForEach(shop.orderedPlates) { status in
            PlateSection(model: model, shop: shop, status: status, failure: $failure)
        }
        let looseEntries = shop.loose.compactMap { status in
            status.items.first.map { LooseEntry(status: status, item: $0) }
        }
        if !looseEntries.isEmpty {
            Section {
                ForEach(looseEntries) { entry in
                    LooseRow(model: model, shop: shop, status: entry.status, item: entry.item, failure: $failure)
                }
            } header: {
                SectionText("build.loose")
            } footer: {
                SectionText("build.loose.footer")
            }
            .listRowBackground(Palette.surface)
        }
    }
}

private struct LooseEntry: Identifiable {
    let status: Workshop.PlateStatus
    let item: Workshop.PlateItem
    var id: String { status.id }
}

/// A printed part no plate covers, with what is known about printing it and a plate's own buttons.
private struct LooseRow: View {
    let model: AppModel
    let shop: Workshop
    let status: Workshop.PlateStatus
    let item: Workshop.PlateItem
    @Binding var failure: LocalizedStringResource?

    var body: some View {
        let spec = shop.spec(item.part.id)
        VStack(alignment: .leading, spacing: Space.tight) {
            PrintRow(item: item, spec: spec, material: status.plate.material)
            if spec?.nozzle == nil, spec?.settings.isEmpty != false {
                Label("build.noDetails", systemImage: "exclamationmark.triangle").labelStyle(.inline)
                    .font(.footnote).foregroundStyle(Palette.attention)
            }
            PlateActions(model: model, shop: shop, status: status, failure: $failure)
        }
        .swipeActions(edge: .trailing) { PrintedOne(model: model, shop: shop, item: item, failure: $failure) }
    }
}

/// One copy came off the printer.
private struct PrintedOne: View {
    let model: AppModel
    let shop: Workshop
    let item: Workshop.PlateItem
    @Binding var failure: LocalizedStringResource?

    var body: some View {
        if item.count.left + item.count.printing > 0 {
            Button("build.printedOne") {
                failure = model.enqueue(Workshop.printed(item.part, line: item.line, quantity: 1, project: shop.project),
                                        label: item.part.code)
            }
            .tint(Palette.done)
        }
    }
}

private struct PlateSection: View {
    let model: AppModel
    let shop: Workshop
    let status: Workshop.PlateStatus
    @Binding var failure: LocalizedStringResource?

    var body: some View {
        let plate = status.plate
        Section {
            if !plate.settings.isEmpty || !plate.notes.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: Space.tight) {
                        if !plate.settings.isEmpty {
                            Text(plate.orderedSettings.map { "\($0.name) \($0.value)" }.joined(separator: " · "))
                                .font(.subheadline.monospaced())
                                .foregroundStyle(Palette.text)
                                .accessibilityLabel(Text("build.settings \(plate.orderedSettings.map { "\($0.name) \($0.value)" }.formatted(.list(type: .and)))"))
                        }
                        if !plate.notes.isEmpty {
                            Text(plate.notes).font(.footnote).foregroundStyle(Palette.secondary)
                        }
                    }
                    .padding(.vertical, Space.tight)
                } label: {
                    Label("build.settings.title", systemImage: "slider.horizontal.3")
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondary)
                }
            }
            ForEach(status.items) { item in
                PrintRow(item: item, spec: shop.spec(item.part.id))
                    .swipeActions(edge: .trailing) {
                        // A trial copy is checked with its plate, never counted toward the BOM.
                        if !plate.trial { PrintedOne(model: model, shop: shop, item: item, failure: $failure) }
                    }
            }
            if shop.build.model != nil {
                NavigationLink(value: BuildRoute.model(shop.build.projectID, .plate(plate.id))) {
                    Label("model.show", systemImage: "cube")
                }
                .accessibilityIdentifier("model-\(plate.id)")
            }
            PlateActions(model: model, shop: shop, status: status, failure: $failure)
        } header: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    (plate.trial ? Text("build.trial \(plate.name)") : Text("build.plate \(plate.name)"))
                        .font(.headline).foregroundStyle(Palette.text)
                    Spacer()
                    PlateBadge(state: status.state, trial: plate.trial)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        if !plate.material.isEmpty {
                            Chip(text: plate.material, tint: Palette.text, background: Palette.surface)
                        }
                        if let nozzle = plate.nozzle {
                            Chip(text: String(localized: "build.nozzle \(nozzle)"), tint: Palette.secondary, background: Palette.surface)
                        }
                        if let printer = plate.printer {
                            Chip(text: printer, tint: Palette.secondary, background: Palette.surface)
                        }
                        if let grams = plate.grams {
                            Chip(text: formatGrams(grams), tint: Palette.secondary, background: Palette.surface)
                        }
                        if let minutes = plate.minutes {
                            Chip(text: formatDuration(minutes), tint: Palette.secondary, background: Palette.surface)
                        }
                    }
                    .fixedSize()
                    Text(verbatim: plateSummary(plate))
                        .lineLimit(nil)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textCase(nil)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(verbatim: plate.name + ", " + plateSummary(plate)))
        }
        .listRowBackground(Palette.surface)
    }

    private func plateSummary(_ plate: BuildPlan.Plate) -> String {
        var parts = plate.material.isEmpty ? [] : [plate.material]
        if let nozzle = plate.nozzle { parts.append(String(localized: "build.nozzle \(nozzle)")) }
        if let printer = plate.printer { parts.append(printer) }
        if let grams = plate.grams { parts.append(formatGrams(grams)) }
        if let minutes = plate.minutes { parts.append(formatDuration(minutes)) }
        return parts.joined(separator: " · ")
    }
}

private struct PlateBadge: View {
    let state: Workshop.PlateState
    let trial: Bool

    var body: some View {
        switch state {
        case .done:
            Label(trial ? LocalizedStringKey("build.state.checked") : "build.state.printed", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Palette.done)
        case .printing:
            Label("build.state.printing", systemImage: "printer.fill").foregroundStyle(Palette.attention)
        case .toPrint:
            Label("build.state.toPrint", systemImage: "circle").foregroundStyle(Palette.secondary)
        }
    }
}

private struct PrintRow: View {
    let item: Workshop.PlateItem
    let spec: BuildPlan.PrintSpec?
    /// Set for a part on no plate. Its details are all there is, not exceptions to a plate's.
    var material: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.row) {
            VStack(alignment: .leading, spacing: Space.tight) {
                Text(item.part.name).font(.body).foregroundStyle(Palette.text)
                Text(item.part.code).font(.footnote.monospaced()).foregroundStyle(Palette.secondary)
                if let spec, !spec.notes.isEmpty {
                    Text(spec.notes).font(.footnote).foregroundStyle(Palette.secondary)
                }
                let details = details
                if !details.isEmpty {
                    Text(details).font(.footnote.monospaced())
                        .foregroundStyle(material == nil ? Palette.attention : Palette.text)
                }
            }
            Spacer(minLength: Space.row)
            Text("build.count \(item.count.printed) \(item.count.need)")
                .font(.system(.title3, design: .rounded, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(item.count.left == 0 && item.count.printing == 0 ? Palette.done : Palette.text)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.count.printing > 0 ? Text("build.printingCount \(item.count.printing)") : Text(verbatim: ""))
        .accessibilityIdentifier("print-\(item.part.code)")
    }

    private var details: String {
        var parts = [material ?? spec?.material, spec?.nozzle.map { String(localized: "build.nozzle \($0)") }]
            .compactMap { $0 }.filter { !$0.isEmpty }
        parts += (spec?.settings ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
        return parts.joined(separator: " · ")
    }
}

private struct PlateActions: View {
    let model: AppModel
    let shop: Workshop
    let status: Workshop.PlateStatus
    @Binding var failure: LocalizedStringResource?

    var body: some View {
        let plate = status.plate
        RowActions {
            if plate.trial {
                let checked = status.state == .done
                Button(checked ? LocalizedStringKey("build.trial.uncheck") : "build.trial.check") {
                    var commands = [LedgerCommand(type: .markStep, projectID: shop.build.projectID, step: Build.trialKey(plate),
                                                  done: !checked)]
                    if !checked { commands += shop.finish(status) }
                    failure = model.enqueue(commands, label: plate.name)
                }
                .accessibilityIdentifier("trial-\(plate.id)")
            } else {
                if status.state == .toPrint {
                    Button("build.start") { failure = model.enqueue(shop.start(status), label: plate.name) }
                        .accessibilityIdentifier("start-\(plate.id)")
                }
                if status.state != .done {
                    Button("build.finish") { failure = model.enqueue(shop.finish(status), label: plate.name) }
                        .accessibilityIdentifier("finish-\(plate.id)")
                }
                if status.state == .printing {
                    Button("build.stop", role: .destructive) { failure = model.enqueue(shop.stop(status), label: plate.name) }
                }
            }
        }
    }
}

// MARK: Assemble

struct AssemblySteps: View {
    let model: AppModel
    let shop: Workshop
    @Binding var failure: LocalizedStringResource?

    var body: some View {
        if shop.steps.isEmpty {
            Text(shop.build.revision == 0 ? LocalizedStringKey("build.noPlan") : "build.noSteps")
                .foregroundStyle(Palette.secondary).listRowSeparator(.hidden).listRowBackground(Color.clear)
        } else {
            progress
        }
        ForEach(shop.phases) { phase in
            Section {
                ForEach(phase.steps) { status in
                    StepRow(status: status, project: shop.build.projectID) {
                        failure = model.enqueue(LedgerCommand(type: .markStep, projectID: shop.build.projectID,
                                                              step: status.id, done: !status.progress.done),
                                                label: status.step.title)
                    }
                }
            } header: {
                Text(verbatim: phase.name).foregroundStyle(Palette.secondary)
            }
            .listRowBackground(Palette.surface)
        }
    }

    private var progress: some View {
        Section {
            VStack(alignment: .leading, spacing: Space.row) {
                Text("build.stepsDone \(shop.stepsDone) \(shop.steps.count)")
                    .font(.title2.weight(.semibold)).foregroundStyle(Palette.text)
                ProgressCapsule(completed: shop.stepsDone, total: max(1, shop.steps.count))
                    .accessibilityHidden(true)
                if let next = shop.nextStep {
                    NavigationLink(value: BuildRoute.step(shop.build.projectID, next.id)) {
                        VStack(alignment: .leading, spacing: Space.tight) {
                            Text("build.next").font(.footnote.weight(.semibold)).foregroundStyle(Palette.action)
                            Text(next.step.title).font(.headline).foregroundStyle(Palette.text)
                        }
                    }
                    .accessibilityIdentifier("nextStep")
                } else if !shop.steps.isEmpty {
                    Label("build.allDone", systemImage: "checkmark.circle.fill")
                        .labelStyle(.inline)
                        .font(.headline)
                        .foregroundStyle(Palette.done)
                        .symbolEffect(.bounce, value: shop.nextStep == nil)
                }
            }
            .padding(.vertical, Space.tight)
        }
        .listRowBackground(Palette.surface)
    }
}

private struct StepRow: View {
    let status: Workshop.StepStatus
    let project: UUID
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: Space.row) {
            Button(action: toggle) {
                Image(systemName: status.progress.done ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(status.progress.done ? Palette.done : Palette.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: Space.touch, height: Space.touch)
            }
            .buttonStyle(.borderless)
            .sensoryFeedback(.success, trigger: status.progress.done) { _, new in new }
            .accessibilityLabel(status.progress.done ? Text("build.step.undo \(status.step.title)") : Text("build.step.done \(status.step.title)"))
            .accessibilityIdentifier("tick-\(status.id)")
            NavigationLink(value: BuildRoute.step(project, status.id)) {
                VStack(alignment: .leading, spacing: Space.tight) {
                    Text(status.step.title)
                        .foregroundStyle(status.progress.done ? Palette.secondary : Palette.text)
                    if !status.progress.note.isEmpty {
                        Text(status.progress.note).font(.footnote).foregroundStyle(Palette.secondary)
                    }
                    if !status.parts.isEmpty, !status.progress.done {
                        PartsInHand(missing: status.missing.count)
                    }
                }
            }
        }
    }
}

private struct PartsInHand: View {
    let missing: Int

    var body: some View {
        if missing == 0 {
            Label("build.partsInHand", systemImage: "checkmark").labelStyle(.inline)
                .font(.footnote).foregroundStyle(Palette.done)
        } else {
            Label("build.partsMissing \(missing)", systemImage: "exclamationmark.circle").labelStyle(.inline)
                .font(.footnote).foregroundStyle(Palette.attention)
        }
    }
}

private struct StepDetail: View {
    let model: AppModel
    let shop: Workshop
    let status: Workshop.StepStatus
    /// Starts as the saved note, once. Coming back from a part keeps what's typed.
    @State private var note: String
    @State private var installing = false
    @State private var failure: LocalizedStringResource?

    init(model: AppModel, shop: Workshop, status: Workshop.StepStatus) {
        self.model = model
        self.shop = shop
        self.status = status
        _note = State(initialValue: status.progress.note)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: Space.row) {
                    Text(status.step.phase).font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary)
                    Text(status.step.title).font(.title3.weight(.semibold)).foregroundStyle(Palette.text)
                    if !status.step.detail.isEmpty {
                        Text(status.step.detail).foregroundStyle(Palette.text)
                    }
                }
                .padding(.vertical, Space.tight)
                Toggle("build.step.toggle", isOn: Binding(get: { status.progress.done }, set: { done in
                    failure = model.enqueue(LedgerCommand(type: .markStep, projectID: shop.build.projectID,
                                                          step: status.id, done: done), label: status.step.title)
                }))
                .accessibilityIdentifier("stepDone")
                if shop.build.model != nil {
                    NavigationLink(value: BuildRoute.model(shop.build.projectID, .step(status.id))) {
                        Label("model.show", systemImage: "cube")
                    }
                    .accessibilityIdentifier("stepModel")
                }
            }
            .listRowBackground(Palette.surface)
            if !status.parts.isEmpty {
                let fittings = shop.fittings(for: status)
                Section(titled: "build.step.parts") {
                    ForEach(status.parts) { entry in
                        NavigationLink(value: BuildRoute.part(entry.part.id)) {
                            HStack {
                                PartLabel(code: entry.part.code, name: entry.part.name, detail: nil)
                                Spacer()
                                PartState(entry: entry)
                            }
                        }
                    }
                    if !fittings.isEmpty {
                        Button("install.action") { installing = true }.accessibilityIdentifier("installParts")
                    }
                }
                .listRowBackground(Palette.surface)
            }
            Section {
                TextField("build.step.note", text: $note, axis: .vertical)
                    .onSubmit(saveNote)
                Button("build.step.saveNote", action: saveNote)
                    .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines) == status.progress.note)
            } footer: {
                if let failure { ErrorLabel(message: failure) }
            }
            .listRowBackground(Palette.surface)
        }
        .screenBackground()
        .navigationTitle("build.step.title")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $installing) {
            InstallSheet(model: model, label: status.step.title, fittings: shop.fittings(for: status))
        }
    }

    private func saveNote() {
        failure = model.enqueue(LedgerCommand(type: .markStep, projectID: shop.build.projectID, note: note,
                                              step: status.id), label: status.step.title)
    }
}

private struct PartState: View {
    let entry: Workshop.StepPart

    var body: some View {
        if let line = entry.line {
            let have = min(line.quantity, line.held)
            if (line.installed ?? 0) >= line.quantity {
                Label("build.installed", systemImage: "wrench.and.screwdriver").labelStyle(.inline)
                    .font(.footnote).foregroundStyle(Palette.done)
            } else if have >= line.quantity {
                Label("build.inHand", systemImage: "checkmark").labelStyle(.inline)
                    .font(.footnote).foregroundStyle(Palette.done)
            } else {
                (entry.part.isPrinted ? Text("build.toPrint \(line.quantity - have)") : Text("build.toBuy \(line.quantity - have)"))
                    .font(.footnote).foregroundStyle(Palette.attention)
            }
        }
    }
}

// MARK: Formatting

private func formatGrams(_ value: Double) -> String {
    Measurement(value: value, unit: UnitMass.grams)
        .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
}

private func formatDuration(_ minutes: Double) -> String {
    Duration.seconds(Int(minutes.rounded()) * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
}

#if DEBUG
#Preview("Print") {
    let model = AppModel.buildPreview
    List { PrintQueue(model: model, shop: model.workshops[0], failure: .constant(nil)) }.screenBackground()
}
#Preview("Assemble") {
    let model = AppModel.buildPreview
    NavigationStack {
        List { AssemblySteps(model: model, shop: model.workshops[0], failure: .constant(nil)) }.screenBackground()
            .buildDestinations(model)
    }
}
#endif
