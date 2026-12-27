import PhotosUI
import SwiftUI

/// One project's thread with its agent: what the engineer asked, how far each message got, and what came back.
struct ConversationView: View {
    let model: AppModel
    let projectID: UUID
    @State private var part: Part.ID?
    @State private var unbinding = false
    @State private var failure: LocalizedStringResource?
    @Environment(\.scenePhase) private var scenePhase

    init(model: AppModel, topic: AgentTopic) {
        self.model = model
        projectID = topic.projectID
        _part = State(initialValue: topic.partID)
    }

    var body: some View {
        let thread = model.binding(for: projectID)
        let exchanges = model.conversation(projectID)
        let proposals = model.proposals.filter { $0.projectID == projectID }
        let name = model.projects.first { $0.projectID == projectID }?.name ?? thread?.0.project ?? ""
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.page) {
                ThreadHeader(thread: thread, connected: model.connected)
                if let failure { ErrorLabel(message: failure) }
                if exchanges.isEmpty, proposals.isEmpty {
                    Text("agent.conversation.empty")
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondary)
                }
                ForEach(exchanges) { ExchangeView(model: model, exchange: $0, bound: thread != nil) }
                ForEach(proposals) { ProposalCard(model: model, proposal: $0) }
            }
            .padding(Space.page)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.background)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if thread != nil {
                Menu {
                    Button("agent.unbind", systemImage: "link", role: .destructive) { unbinding = true }
                } label: {
                    Label("common.more", systemImage: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("agent.unbind.title", isPresented: $unbinding, titleVisibility: .visible) {
            Button("agent.unbind", role: .destructive) {
                guard let binding = thread?.0 else { return }
                Task { failure = await model.unbind(binding) }
            }
        } message: {
            Text("agent.unbind.message")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Composer(model: model, projectID: projectID, projectName: name, part: $part, bound: thread != nil)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // Fast enough to follow a turn, and only while someone is watching in the foreground.
            while !Task.isCancelled {
                await model.refreshRelay()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

private struct ThreadHeader: View {
    let thread: (ThreadBinding, Workstation)?
    let connected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            if let thread {
                let binding = thread.0
                let host = thread.1
                Text(binding.label).font(.headline).foregroundStyle(Palette.text)
                Text("agent.thread.on \(binding.agent.capitalized) \(host.name)")
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
                if !connected {
                    Label("agent.phoneOffline", systemImage: "iphone.slash")
                        .labelStyle(.inline)
                        .font(.footnote)
                        .foregroundStyle(Palette.attention)
                } else {
                    HostStatus(host: host).font(.footnote)
                    if !host.online {
                        Text("agent.hostOffline").font(.footnote).foregroundStyle(Palette.secondary)
                    }
                }
            } else {
                Label("agent.notBound", systemImage: "link")
                    .labelStyle(.inline)
                    .font(.headline)
                    .foregroundStyle(Palette.attention)
                Text("agent.noThreads.detail").font(.subheadline).foregroundStyle(Palette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ExchangeView: View {
    let model: AppModel
    let exchange: Exchange
    let bound: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            VStack(alignment: .trailing, spacing: Space.tight) {
                VStack(alignment: .leading, spacing: Space.row) {
                    if let photo = exchange.photo { PhotoThumbnail(name: photo, side: 160) }
                    Text(exchange.text).foregroundStyle(Palette.text).textSelection(.enabled)
                }
                .padding(Space.row)
                .background(Palette.actionSoft, in: .rect(cornerRadius: Space.corner))
                DeliveryLine(model: model, exchange: exchange, bound: bound)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, Space.section)
            ForEach(exchange.replies) { reply in
                switch reply {
                case .agent(_, let text):
                    Text(Self.markdown(text))
                        .foregroundStyle(Palette.text)
                        .textSelection(.enabled)
                        .padding(Space.row)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.surface, in: .rect(cornerRadius: Space.corner))
                case .activity(_, let item, let status, let files):
                    Label {
                        Text(Self.activity(item: item, status: status, files: files))
                    } icon: {
                        Image(systemName: status == "completed" ? "checkmark.circle" : "exclamationmark.circle")
                    }
                        .labelStyle(.inline)
                        .font(.footnote)
                        .foregroundStyle(status == "completed" ? Palette.secondary : Palette.attention)
                case .request(let request):
                    RequestCard(model: model, request: request)
                }
            }
        }
    }

    private final class MarkdownEntry {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let markdownCache: NSCache<NSString, MarkdownEntry> = {
        let cache = NSCache<NSString, MarkdownEntry>()
        cache.countLimit = 200
        return cache
    }()

    static func markdown(_ text: String) -> AttributedString {
        let key = text as NSString
        if let hit = markdownCache.object(forKey: key) { return hit.value }
        let parsed = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        markdownCache.setObject(MarkdownEntry(parsed), forKey: key)
        return parsed
    }

    static func activity(item: String, status: String, files: Int?) -> LocalizedStringResource {
        switch (item, status) {
        case ("fileChange", "completed"):
            if let files { return "activity.files \(files)" }
            return "activity.fileChange"
        case ("command", "completed"): return "activity.command"
        case ("webSearch", "completed"): return "activity.webSearch"
        case ("toolCall", "completed"): return "activity.toolCall"
        case ("plan", "completed"): return "activity.plan"
        case (_, "declined"): return "activity.declined"
        case (_, "failed"): return "activity.failed"
        default: return "activity.other"
        }
    }
}

/// Where the message is. Delivery is said apart from what the agent did with it.
private struct DeliveryLine: View {
    let model: AppModel
    let exchange: Exchange
    let bound: Bool
    @State private var failure: LocalizedStringResource?
    @State private var working = false

    var body: some View {
        VStack(alignment: .trailing, spacing: Space.tight) {
            Label { Text(label) } icon: {
                Image(systemName: icon)
                    .symbolEffect(.pulse, isActive: exchange.delivery == .working)
            }
                .labelStyle(.inline)
                .font(.footnote)
                .foregroundStyle(tint)
            if exchange.delivery == .checking {
                Text("delivery.checking.detail")
                    .font(.footnote)
                    .foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.trailing)
            }
            if let queued = exchange.queued, let reason = queued.refused {
                Text(AppModel.message(for: reason))
                    .font(.footnote)
                    .foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.trailing)
            }
            if let failure { ErrorLabel(message: failure) }
            RowActions {
                if let queued = exchange.queued {
                    if queued.refused != nil, bound {
                        Button("agent.retry") { model.retry(queued) }
                    }
                    Button("agent.discard", role: .destructive) { model.discard(queued) }
                } else {
                    if exchange.delivery == .checking {
                        Button("agent.resend") { act { await model.resend(message: exchange.id) } }
                    }
                    if exchange.delivery.cancellable {
                        Button("agent.cancelMessage", role: .destructive) { act { await model.cancel(message: exchange.id) } }
                    }
                }
            }
            .font(.subheadline)
            .disabled(working)
        }
    }

    private func act(_ work: @escaping () async -> LocalizedStringResource?) {
        working = true
        Task {
            failure = await work()
            working = false
        }
    }

    private var label: LocalizedStringResource {
        switch exchange.delivery {
        case .onPhone: "delivery.onPhone"
        case .needsReview: "delivery.needsReview"
        case .waitingForWorkstation: "delivery.waitingForWorkstation"
        case .waitingForTurn: "delivery.waitingForTurn"
        case .delivered: "delivery.delivered"
        case .sending: "delivery.sending"
        case .working: "delivery.working"
        case .checking: "delivery.checking"
        case .answered: "delivery.answered"
        case .failed: "delivery.failed"
        case .interrupted: "delivery.interrupted"
        case .cancelled: "delivery.cancelled"
        }
    }

    private var icon: String {
        switch exchange.delivery {
        case .onPhone: "iphone"
        case .needsReview, .checking, .failed, .interrupted: "exclamationmark.triangle"
        case .waitingForWorkstation, .waitingForTurn: "clock"
        case .delivered, .sending: "paperplane"
        case .working: "ellipsis"
        case .answered: "checkmark"
        case .cancelled: "xmark"
        }
    }

    private var tint: Color {
        switch exchange.delivery {
        case .needsReview, .checking, .failed, .interrupted, .onPhone: Palette.attention
        case .answered: Palette.done
        default: Palette.secondary
        }
    }
}

/// A question, or a request to run a command or change files. The agent waits until it is answered or expires.
private struct RequestCard: View {
    let model: AppModel
    let request: AgentRequest

    var body: some View {
        // Only open requests need a periodic timer; closed and expired cards stop waking up.
        if request.state == .open {
            TimelineView(.periodic(from: .now, by: 5)) { context in
                RequestCardContent(model: model, request: request, now: context.date)
            }
        } else {
            RequestCardContent(model: model, request: request, now: .distantPast)
        }
    }
}

private struct RequestCardContent: View {
    let model: AppModel
    let request: AgentRequest
    let now: Date
    @State private var choices: [String: String] = [:]
    @State private var typed: [String: String] = [:]
    @State private var sending = false
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let state = request.current(at: now)
        VStack(alignment: .leading, spacing: Space.row) {
            Label { Text(heading) } icon: {
                Image(systemName: request.isApproval ? "hand.raised" : "questionmark.bubble")
            }
                .labelStyle(.inline)
                .font(.headline)
                .foregroundStyle(Palette.text)
            if request.isApproval { approval } else { questions(open: state == .open) }
            if let failure { ErrorLabel(message: failure) }
            switch state {
            case .open:
                if let expires = request.expires {
                    HStack(spacing: Space.tight) {
                        Text("request.expiresIn")
                        Text(timerInterval: now...max(now, expires), countsDown: true)
                            .monospacedDigit()
                    }
                    .font(.footnote)
                    .foregroundStyle(Palette.secondary)
                }
                actions
            case .answered:
                Label { Text(answeredText) } icon: { Image(systemName: "checkmark") }
                    .labelStyle(.inline)
                    .foregroundStyle(Palette.done)
            case .applied:
                Label("request.applied", systemImage: "checkmark").labelStyle(.inline).foregroundStyle(Palette.done)
            case .expired:
                Label("request.expired", systemImage: "clock.badge.xmark")
                    .labelStyle(.inline)
                    .foregroundStyle(Palette.secondary)
            }
        }
        .padding(Space.page)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: .rect(cornerRadius: Space.corner))
        .overlay {
            RoundedRectangle(cornerRadius: Space.corner)
                .strokeBorder(state == .open ? Palette.action : .clear, lineWidth: 2)
        }
    }

    @ViewBuilder private var approval: some View {
        if let command = request.command {
            Text(verbatim: command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .padding(Space.row)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.background, in: .rect(cornerRadius: Space.row))
        }
        ForEach(request.files, id: \.self) { file in
            Text(verbatim: file).font(.callout.monospaced()).foregroundStyle(Palette.text)
        }
        if let folder = request.folder {
            LabeledContent("request.folder") { Text(verbatim: folder).font(.callout.monospaced()) }
                .font(.footnote)
        }
        if let reason = request.reason, !reason.isEmpty {
            Text(reason).font(.subheadline).foregroundStyle(Palette.secondary)
        }
    }

    @ViewBuilder private func questions(open: Bool) -> some View {
        ForEach(request.questions) { question in
            VStack(alignment: .leading, spacing: Space.tight) {
                if !question.header.isEmpty {
                    Text(question.header).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                }
                Text(question.question).foregroundStyle(Palette.text)
                if open {
                    ForEach(question.options, id: \.self) { option in
                        let chosen = choices[question.id] == option.label
                        Button {
                            choices[question.id] = option.label
                            typed[question.id] = nil
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: Space.row) {
                                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(Palette.action)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.label).foregroundStyle(Palette.text)
                                    if !option.description.isEmpty {
                                        Text(option.description).font(.footnote).foregroundStyle(Palette.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(minHeight: Space.touch)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                    if question.other || question.options.isEmpty {
                        TextField("request.other", text: Binding(
                            get: { typed[question.id] ?? "" },
                            set: { typed[question.id] = $0; if !$0.isEmpty { choices[question.id] = nil } }
                        ), axis: .vertical)
                        .borderedField()
                    }
                }
            }
        }
    }

    private var answers: [String: [String]]? {
        var result: [String: [String]] = [:]
        for question in request.questions {
            let text = typed[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let value = text.isEmpty ? choices[question.id] : String(text.prefix(500)) else { return nil }
            result[question.id] = [value]
        }
        return result
    }

    @ViewBuilder private var actions: some View {
        let send: (API.Answer) -> Void = { answer in
            sending = true
            Task {
                failure = await model.answer(request.id, with: answer)
                sending = false
            }
        }
        Group {
            if request.isApproval {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.row) {
                        Button("request.decline") { send(.init(decision: "decline")) }.buttonStyle(.secondary)
                        Button("request.allowOnce") { send(.init(decision: "accept")) }.buttonStyle(.primary)
                    }
                    VStack(spacing: Space.row) {
                        Button("request.allowOnce") { send(.init(decision: "accept")) }.buttonStyle(.primary)
                        Button("request.decline") { send(.init(decision: "decline")) }.buttonStyle(.secondary)
                    }
                }
            } else {
                VStack(spacing: Space.row) {
                    Button("request.send") { send(.init(answers: answers)) }
                        .buttonStyle(.primary)
                        .disabled(answers == nil)
                    Button("request.later") { send(.init(decision: "later")) }.buttonStyle(.secondary)
                }
            }
        }
        .disabled(sending)
    }

    private var heading: LocalizedStringResource {
        switch request.type {
        case "question": "request.question"
        case "command": "request.command"
        default: "request.fileChange"
        }
    }

    private var answeredText: LocalizedStringResource {
        switch request.decision {
        case "accept": "request.allowed"
        case "decline": "request.declined"
        case "later": "request.deferred"
        default: "request.answered"
        }
    }
}

private struct Composer: View {
    let model: AppModel
    let projectID: UUID
    let projectName: String
    @Binding var part: Part.ID?
    let bound: Bool
    @State private var draft = ""
    @State private var photo: UIImage?
    @State private var picked: PhotosPickerItem?
    @State private var load = AttachmentLoad()
    @State private var preparation: Task<Void, Never>?
    @State private var choosing = false
    @State private var shooting = false
    @State private var sending = false
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let topic = part.flatMap { model.part($0)?.part }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: Space.row) {
            if let failure { ErrorLabel(message: failure) }
            if load.current != nil {
                HStack {
                    ProgressView("agent.photo.preparing")
                    Spacer()
                    Button("common.cancel") { cancelPreparation() }.buttonStyle(.row)
                }
            }
            if text.count > Conversation.draftLimit {
                ErrorLabel(message: "agent.draft.over \(text.count - Conversation.draftLimit)")
            } else if text.count >= Conversation.draftLimit - 200 {
                Text("agent.draft.count \(text.count) \(Conversation.draftLimit)")
                    .font(.caption).foregroundStyle(Palette.secondary)
            }
            if topic != nil || photo != nil {
                HStack(spacing: Space.row) {
                    if let topic {
                        HStack(spacing: Space.tight) {
                            Text("agent.about \(topic.code)").font(.subheadline).lineLimit(1)
                            Button { part = nil } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .frame(width: Space.touch, height: Space.touch)
                                    .contentShape(.rect)
                            }
                            .accessibilityLabel(Text("agent.about.remove"))
                            .accessibilityIdentifier("removeTopic")
                        }
                        .foregroundStyle(Palette.action)
                        .padding(.leading, Space.row)
                        .background(Palette.actionSoft, in: .capsule)
                    }
                    if let photo {
                        ZStack(alignment: .topTrailing) {
                            Image(uiImage: photo)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 56, height: 56)
                                .clipShape(.rect(cornerRadius: Space.row))
                                .accessibilityLabel(Text("agent.photo.attached"))
                            Button { self.photo = nil } label: {
                                // The mark sits on the photo's corner. The rest of the area is easier to hit.
                                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                                    .frame(width: Space.touch, height: Space.touch, alignment: .topTrailing)
                                    .contentShape(.rect)
                            }
                            .accessibilityLabel(Text("agent.photo.remove"))
                            .accessibilityIdentifier("removePhoto")
                            .offset(x: 6, y: -6)
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: Space.row) {
                Menu {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button("agent.photo.take", systemImage: "camera") { shooting = true }
                    }
                    Button("agent.photo.choose", systemImage: "photo.on.rectangle") { choosing = true }
                } label: {
                    Image(systemName: "camera").font(.title3).frame(width: Space.touch, height: Space.touch)
                }
                .accessibilityLabel(Text("agent.photo.add"))
                TextField("agent.compose", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .padding(.horizontal, Space.row)
                    .padding(.vertical, 10)
                    .frame(minHeight: Space.touch)
                    .background(Palette.surface, in: .rect(cornerRadius: 22))
                    .disabled(sending)
                Button {
                    guard !sending, picked == nil, Conversation.canSend(text, loading: load.current != nil) else { return }
                    let messageText = Conversation.text(text, about: topic, in: projectName)
                    let attached = photo
                    sending = true
                    Task {
                        let issue = await model.sendMessage(project: projectID, text: messageText, photo: attached)
                        sending = false
                        failure = issue
                        if issue == nil {
                            draft = ""
                            photo = nil
                            part = nil
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.largeTitle)
                        .frame(width: Space.touch, height: Space.touch)
                }
                .accessibilityLabel(Text("agent.send"))
                .disabled(picked != nil || !Conversation.canSend(text, loading: load.current != nil))
            }
        }
        .disabled(!bound || sending)
        .padding(.horizontal, Space.page)
        .padding(.vertical, Space.row)
        .background(Palette.background)
        .photosPicker(isPresented: $choosing, selection: Binding(get: { picked }, set: { item in
            guard let item else { return }
            picked = item
            prepare {
                guard let data = try? await item.loadTransferable(type: Data.self), !Task.isCancelled else { return nil }
                return await PhotoStore.fitted(data)
            }
        }), matching: .images)
        .fullScreenCover(isPresented: $shooting) {
            CameraPicker { image in prepare { await PhotoStore.fitted(image) } }.ignoresSafeArea()
        }
    }

    private func cancelPreparation() {
        load.cancel()
        preparation?.cancel()
        preparation = nil
        picked = nil
    }

    private func prepare(_ image: @escaping () async -> UIImage?) {
        preparation?.cancel()
        let id = load.begin()
        photo = nil
        failure = nil
        preparation = Task { @MainActor in
            let result = await image()
            guard !Task.isCancelled, load.finish(id) else { return }
            photo = result
            if result == nil { failure = "agent.photoFailed" }
            picked = nil
            preparation = nil
        }
    }
}

private struct PhotoThumbnail: View {
    let name: String
    let side: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?
    @State private var missing = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(.rect(cornerRadius: Space.row))
                    .accessibilityLabel(Text("agent.photo.attached"))
            } else if missing || name.isEmpty {
                // Sent from another device, or removed from this one.
                Label("agent.photo.attached", systemImage: "photo")
                    .labelStyle(.inline)
                    .font(.footnote)
                    .foregroundStyle(Palette.secondary)
            } else {
                RoundedRectangle(cornerRadius: Space.row)
                    .fill(Palette.surface)
                    .frame(width: side, height: side)
                    .accessibilityHidden(true)
            }
        }
        .task(id: name) {
            guard !name.isEmpty else { return }
            image = await PhotoStore.thumbnails.image(name, pixels: side * scale)
            missing = image == nil
        }
    }
}

/// The system camera. Only the picture comes back; it is re-encoded before it is saved.
private struct CameraPicker: UIViewControllerRepresentable {
    let taken: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker

        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.taken(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

#if DEBUG
#Preview("Conversation") {
    let model = AppModel.agentPreview
    NavigationStack { ConversationView(model: model, topic: AgentTopic(projectID: model.threads[0].binding.projectID)) }
}
#Preview("About a part") {
    let model = AppModel.agentPreview
    NavigationStack {
        ConversationView(model: model, topic: AgentTopic(projectID: model.threads[0].binding.projectID, partID: "bearing"))
    }
}
#endif
