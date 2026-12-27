import CoreImage.CIFilterBuiltins
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import Vision

enum RecoveryKey {
    private static let context = CIContext()

    static func isValid(_ value: String) -> Bool { value.count == 81 && value.hasPrefix("prk1.") }

    nonisolated static func qrImage(_ key: String) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(key.utf8)
            guard let image = filter.outputImage,
                  let rendered = context.createCGImage(image, from: image.extent) else { return nil }
            return UIImage(cgImage: rendered)
        }.value
    }

    /// Decoding a full-size photo is too slow for the main actor.
    static func read(from photo: Data) async -> String? {
        await Task.detached(priority: .userInitiated) {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try? VNImageRequestHandler(data: photo).perform([request])
            return (request.results ?? []).compactMap(\.payloadStringValue).first(where: isValid)
        }.value
    }
}

/// Opens an existing account with the key saved when it was created.
struct RecoverySheet: View {
    let model: AppModel
    let server: String
    @State private var key = ""
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.page) {
                    Text("recovery.description").foregroundStyle(Palette.secondary)
                    KeyField(title: "recovery.field", key: $key)
                    if let error = model.error { ErrorLabel(message: error) }
                }
                .padding(Space.page)
            }
            .background(Palette.background)
            .navigationTitle("recovery.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") {
                        model.clearError()
                        dismiss()
                    }
                }
            }
            .bottomActions {
                Button {
                    Task { await model.open(server: server, key: trimmed) }
                } label: {
                    if model.busy { ProgressView().tint(Palette.onAction).accessibilityLabel(Text("welcome.connecting")) }
                    else { Text("recovery.continue") }
                }
                .buttonStyle(.primary)
                .disabled(trimmed.isEmpty || model.busy)
            }
        }
    }
}

/// A key typed, pasted, filled by a password manager or read from a saved QR.
struct KeyField: View {
    let title: LocalizedStringKey
    @Binding var key: String
    @State private var photo: PhotosPickerItem?
    @State private var photoError = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            SecureField(title, text: $key, prompt: Text(title).foregroundStyle(Palette.secondary))
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(16)
                .background(Palette.surface, in: .rect(cornerRadius: Space.corner))
            #if DEBUG
            if CommandLine.arguments.contains("-keyProbe") {
                Text(verbatim: "app holds \(key.count), starts \(key.hasPrefix("prk1.")), sum \(key.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % 1_000_003 })")
                    .accessibilityIdentifier("keyProbe")
            }
            #endif
            PhotosPicker(selection: $photo, matching: .images) {
                Label("recovery.photo", systemImage: "qrcode.viewfinder").frame(minHeight: Space.touch)
            }
            if photoError { ErrorLabel(message: "recovery.photo.invalid") }
        }
        .task(id: photo) {
            guard let photo else { return }
            let data = try? await photo.loadTransferable(type: Data.self)
            var found: String?
            if let data, data.count < 20_000_000 { found = await RecoveryKey.read(from: data) }
            guard !Task.isCancelled else { return }
            if let found { key = found }
            photoError = found == nil
        }
    }
}

/// A new key as a QR and as text.
struct KeyDisplay: View {
    let key: String
    @State private var qr: UIImage?

    var body: some View {
        VStack(spacing: Space.page) {
            if let qr {
                Image(uiImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 200)
                    .padding(16)
                    // Scanners need dark modules on white in either appearance.
                    .background(.white, in: .rect(cornerRadius: Space.corner))
                    .accessibilityLabel(Text("recovery.qr.label"))
            }
            Text(key)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Palette.text)
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.surface, in: .rect(cornerRadius: Space.corner))
            Text("recovery.qr.help")
                .font(.footnote)
                .foregroundStyle(Palette.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: key) { qr = await RecoveryKey.qrImage(key) }
    }
}

struct CopyKeyButton: View {
    let key: String
    @Binding var copied: Bool

    var body: some View {
        Button {
            UIPasteboard.general.setItems(
                [[UTType.utf8PlainText.identifier: key]],
                options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(120)]
            )
            copied = true
        } label: {
            Label(copied ? LocalizedStringKey("recovery.copied") : "recovery.copy", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .sensoryFeedback(.success, trigger: copied)
    }
}

/// Shown once, straight after an account is created. There is no other way back in.
struct RecoveryCard: View {
    let key: String
    @State private var copied = false
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.page) {
                    Text("recovery.save.description")
                        .foregroundStyle(Palette.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    KeyDisplay(key: key)
                }
                .padding(Space.page)
            }
            .background(Palette.background)
            .navigationTitle("recovery.save.title")
            .navigationBarTitleDisplayMode(.inline)
            .bottomActions {
                CopyKeyButton(key: key, copied: $copied).buttonStyle(.primary)
                Button("recovery.saved") { if copied { dismiss() } else { confirming = true } }
                    .buttonStyle(.secondary)
                    .confirmationDialog("recovery.confirm.title", isPresented: $confirming, titleVisibility: .visible) {
                        Button("recovery.confirm.action") { dismiss() }
                    } message: {
                        Text("recovery.confirm.message")
                    }
            }
        }
    }
}

#if DEBUG
#Preview("Save the key") {
    RecoveryCard(key: "prk1." + String(repeating: "0", count: 32) + "." + String(repeating: "a", count: 43))
}
#endif
