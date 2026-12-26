import SwiftUI

enum Palette {
    static let background = Color("SurfaceBackground")
    static let surface = Color("SurfaceRaised")
    static let text = Color("TextPrimary")
    static let secondary = Color("TextSecondary")
    static let action = Color("ActionPrimary")
    static let onAction = Color("ActionOnPrimary")
    static let actionSoft = Color("ActionSoft")
    static let attention = Color("StatusAttention")
    /// The system's red is too faint for body text on our surfaces.
    static let danger = Color("StatusDanger")
    static let done = Color("StatusDone")
    static let doneSoft = Color("StatusDoneSoft")
    static let modelPrinted = Color("ModelPrinted")
    static let modelBought = Color("ModelBought")
    static let modelReference = Color("ModelReference")
    static let modelWaiting = Color("ModelWaiting")
}

enum Space {
    static let tight: CGFloat = 4
    static let row: CGFloat = 12
    static let page: CGFloat = 24
    static let section: CGFloat = 32
    static let touch: CGFloat = 44
    static let corner: CGFloat = 16
}

/// `.borderedProminent` draws white text, which is unreadable on the pale dark-mode action color.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(Palette.onAction)
            .padding(.horizontal, Space.row)
            .padding(.vertical, Space.row)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.action, in: .capsule)
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(Palette.action)
            .padding(.horizontal, Space.row)
            .padding(.vertical, Space.row)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.actionSoft, in: .capsule)
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
    }
}

/// A text button inside a row. `.borderless` takes taps only on the text itself, about 20 points high.
struct RowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? Palette.danger : Palette.action)
            .frame(minWidth: Space.touch, minHeight: Space.touch, alignment: .leading)
            .contentShape(.rect)
            .opacity(isEnabled ? (configuration.isPressed ? 0.5 : 1) : 0.4)
    }
}

extension ButtonStyle where Self == RowButtonStyle {
    static var row: RowButtonStyle { .init() }
}

/// Side by side while the titles fit on one line, otherwise one under the other.
struct RowActions<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.page) { content }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 0) { content }
        }
        .buttonStyle(.row)
    }
}

/// A count beside its name.
struct CountRow: View {
    let title: LocalizedStringKey
    let count: Int

    init(_ title: LocalizedStringKey, _ count: Int) {
        self.title = title
        self.count = count
    }

    var body: some View {
        LabeledContent(title) { Text(count, format: .number).monospacedDigit().foregroundStyle(Palette.secondary) }
    }
}

private struct DangerRow: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View { content.foregroundStyle(Palette.danger.opacity(isEnabled ? 1 : 0.4)) }
}

/// Half height while that is enough. At accessibility sizes it would hide what saving does.
private struct SheetHeight: ViewModifier {
    /// Room for one more field than half height shows.
    let tall: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    func body(content: Content) -> some View {
        content.presentationDetents(typeSize.isAccessibilitySize ? [.large] : [tall ? .fraction(0.7) : .medium, .large])
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { .init() }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondary: SecondaryButtonStyle { .init() }
}

/// The quantity left to buy, ringed by how much of the requirement is already bought.
struct QuantityRing: View {
    let remaining: Int
    let progress: Double
    @ScaledMetric private var diameter: CGFloat
    private let font: Font
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(remaining: Int, progress: Double, large: Bool = false) {
        self.remaining = remaining
        self.progress = progress
        _diameter = ScaledMetric(wrappedValue: large ? 120 : 52, relativeTo: large ? .largeTitle : .title3)
        font = large ? .system(.largeTitle, design: .rounded, weight: .bold)
            : .system(.title3, design: .rounded, weight: .bold)
    }

    private var covered: Bool { remaining == 0 }
    private var lineWidth: CGFloat { max(3, diameter / 16) }

    var body: some View {
        ZStack {
            Circle().fill(covered ? Palette.doneSoft : Palette.actionSoft)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(covered ? Palette.done : Palette.action,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(lineWidth / 2)
            if covered {
                Image(systemName: "checkmark")
                    .font(font)
                    .foregroundStyle(Palette.done)
                    .symbolEffect(.bounce, value: covered)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Text(remaining, format: .number)
                    .font(font)
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .foregroundStyle(Palette.action)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, lineWidth * 2)
            }
        }
        .frame(width: diameter, height: diameter)
        .phaseAnimator([1.0, 1.12, 1.0], trigger: covered) { content, scale in
            content.scaleEffect(covered && !reduceMotion ? scale : 1)
        } animation: { _ in
            .spring(duration: 0.28, bounce: 0.45)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.32), value: remaining)
        .animation(reduceMotion ? nil : .snappy(duration: 0.32), value: progress)
    }
}

/// Smooth animated horizontal progress bar that shifts from cobalt to emerald at 100%.
struct ProgressCapsule: View {
    let completed: Int
    let total: Int
    var height: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fraction: Double { total <= 0 ? 1 : min(1, max(0, Double(completed) / Double(total))) }
    private var done: Bool { total > 0 && completed >= total }

    var body: some View {
        Capsule()
            .fill(done ? Palette.doneSoft : Palette.actionSoft)
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(done ? Palette.done : Palette.action)
                        .frame(width: max(completed > 0 ? height : 0, proxy.size.width * fraction))
                }
            }
            .compositingGroup()
            .clipShape(.capsule)
            .animation(reduceMotion ? nil : .snappy(duration: 0.38), value: fraction)
    }
}

/// Compact pill for metadata tags, specs and status summaries.
struct Chip: View {
    let text: String
    var systemImage: String?
    var tint: Color = Palette.secondary
    var background: Color = Palette.surface

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage).font(.caption2).accessibilityHidden(true)
            }
            Text(verbatim: text).font(.caption.weight(.medium)).lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(background, in: .capsule)
    }
}

/// Lightweight `?` popover for detailed explanations without cluttering forms with long footers.
struct InfoButton: View {
    let message: LocalizedStringKey
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "info.circle")
                .foregroundStyle(Palette.secondary)
                .frame(width: Space.touch, height: Space.touch)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("common.info"))
        .popover(isPresented: $open) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 280, alignment: .leading)
                .padding(Space.row)
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// One-tap copy button with brief checkmark feedback and light haptic.
struct CopyCodeButton: View {
    let value: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = value
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                copied = false
            }
        } label: {
            Label(copied ? LocalizedStringKey("run.copied") : "run.copyCode",
                  systemImage: copied ? "checkmark" : "doc.on.doc")
                .labelStyle(.inline)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(copied ? Palette.done : Palette.action)
                .contentTransition(.symbolEffect(.replace))
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(copied ? Palette.doneSoft : Palette.actionSoft, in: .capsule)
        }
        .buttonStyle(.plain)
        .frame(minHeight: Space.touch)
        .contentShape(.rect)
        .sensoryFeedback(.selection, trigger: copied) { _, new in new }
    }
}

/// Lists reserve a wide icon column for `Label`. Status text needs its icon close by.
struct InlineLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.accessibilityHidden(true)
            configuration.title
        }
    }
}

extension LabelStyle where Self == InlineLabelStyle {
    static var inline: InlineLabelStyle { .init() }
}

struct PartLabel: View {
    let code: String
    let name: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(code).font(.headline).foregroundStyle(Palette.text)
            Text(name).font(.subheadline).foregroundStyle(Palette.secondary)
            if let detail {
                Text(detail).font(.footnote).foregroundStyle(Palette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A section's header or footer. The system draws these in a gray too faint for small text on our background.
struct SectionText: View {
    let key: LocalizedStringKey

    init(_ key: LocalizedStringKey) { self.key = key }

    var body: some View { Text(key).foregroundStyle(Palette.secondary) }
}

extension Section where Parent == SectionText, Content: View, Footer == EmptyView {
    init(titled key: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { SectionText(key) })
    }
}

struct ErrorLabel: View {
    let message: LocalizedStringResource

    var body: some View {
        Label {
            Text(message)
        } icon: {
            Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
        }
        .labelStyle(.inline)
        .font(.subheadline)
        .foregroundStyle(Palette.attention)
    }
}

@MainActor
private enum QuantityPadSelection {
    private static var lastField: ObjectIdentifier?
    private static var lastAt = TimeInterval(0)

    static func selectAllOnce(_ field: UITextField) {
        let id = ObjectIdentifier(field)
        let now = ProcessInfo.processInfo.systemUptime
        // Multiple fields in the same form (e.g. InstallSheet) each observe the notification;
        // deduplicate so `selectAll` runs once per focus event.
        if lastField == id, now - lastAt < 0.05 { return }
        lastField = id
        lastAt = now
        DispatchQueue.main.async { field.selectAll(nil) }
    }
}

extension View {
    /// For a destructive button that is a whole row.
    func dangerRow() -> some View { modifier(DangerRow()) }
    func sheetHeight(tall: Bool = false) -> some View { modifier(SheetHeight(tall: tall)) }

    func screenBackground() -> some View {
        scrollContentBackground(.hidden).background(Palette.background)
    }

    /// Lets iOS 26+ partial sheets show their native Liquid Glass material while keeping our palette on iOS 18–25.
    @ViewBuilder func sheetBackground() -> some View {
        if #available(iOS 26, *) {
            scrollContentBackground(.hidden)
        } else {
            screenBackground()
        }
    }

    @ViewBuilder func glassPill(interactive: Bool = true) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: .capsule)
        } else {
            background(.ultraThinMaterial, in: .capsule)
        }
    }

    @ViewBuilder func glassCircle(interactive: Bool = true) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: .circle)
        } else {
            background(.ultraThinMaterial, in: .circle)
        }
    }

    @ViewBuilder func borderedField() -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27, *) { textFieldStyle(.bordered) } else { textFieldStyle(.roundedBorder) }
        #else
        textFieldStyle(.roundedBorder)
        #endif
    }

    /// A number pad whose number is selected on a tap, so typing replaces it.
    /// iOS 27 puts the cursor before a right-aligned number, where typing 8 over 1 gave 81.
    func quantityPad() -> some View {
        keyboardType(.numberPad)
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                guard let field = note.object as? UITextField, field.keyboardType == .numberPad else { return }
                QuantityPadSelection.selectAllOnce(field)
            }
    }

    /// Actions pinned above the home indicator, within thumb reach.
    /// Uses `safeAreaBar` on iOS 26+ so scrolling content flows cleanly under the controls with native edge blur.
    @ViewBuilder func bottomActions(@ViewBuilder _ content: () -> some View) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: .bottom, spacing: 0) {
                VStack(spacing: Space.row, content: content)
                    .padding(.horizontal, Space.page)
                    .padding(.vertical, Space.row)
                    .frame(maxWidth: .infinity)
            }
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: Space.row, content: content)
                    .padding(.horizontal, Space.page)
                    .padding(.vertical, Space.row)
                    .frame(maxWidth: .infinity)
                    .background(Palette.background)
            }
        }
    }
}
