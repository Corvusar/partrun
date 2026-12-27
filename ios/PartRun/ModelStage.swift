import CryptoKit
import RealityKit
import SwiftUI

/// Downloaded models by SHA-256. Kept for offline use, and left out of backups because an agent can send them again.
/// Each account has its own folder. A model here can be the last copy, so cleaning up one account never touches another's.
enum ModelFiles {
    private static func root() throws -> URL {
        var folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true).appending(path: "PartRun/Models")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }

    private static func folder(_ account: String) throws -> URL {
        // Hashed, so an ID from a server is always a plain folder name.
        let folder = try root().appending(path: hash(Data(account.utf8)))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder
    }

    private static func file(_ sha: String, in folder: URL) throws -> URL {
        guard sha.count == 64, sha.allSatisfy(\.isHexDigit) else { throw ModelBundle.Issue.damaged }
        return folder.appending(path: sha + ".prm")
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func matches(_ data: Data, _ sha: String) -> Bool { hash(data) == sha.lowercased() }

    /// Earlier versions kept every account's models in one folder. An account takes the ones its projects use.
    private static func claim(_ shas: Set<String>, for account: String) {
        guard let root = try? root(), let folder = try? folder(account) else { return }
        for sha in shas {
            guard let old = try? file(sha, in: root), FileManager.default.fileExists(atPath: old.path),
                  let new = try? file(sha, in: folder) else { continue }
            if FileManager.default.fileExists(atPath: new.path) { try? FileManager.default.removeItem(at: old) }
            else { try? FileManager.default.moveItem(at: old, to: new) }
        }
    }

    nonisolated static func read(_ sha: String, account: String) async -> Data? {
        claim([sha], for: account)
        guard let url = try? file(sha, in: folder(account)), let data = try? Data(contentsOf: url), matches(data, sha)
        else { return nil }
        return data
    }

    /// What this account has saved here, with its size. `current` are the models its projects use.
    nonisolated static func saved(_ account: String, current: Set<String>) async -> [String: Int] {
        claim(current, for: account)
        guard let folder = try? folder(account) else { return [:] }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.pathExtension == "prm" }.reduce(into: [:]) { result, file in
            result[file.deletingPathExtension().lastPathComponent] = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
    }

    nonisolated static func delete(_ shas: [String], account: String) async {
        for sha in shas { if let url = try? file(sha, in: folder(account)) { try? FileManager.default.removeItem(at: url) } }
    }

    /// Saves one model and removes those that none of this account's projects use any more.
    nonisolated static func save(_ data: Data, as sha: String, account: String, keeping current: Set<String>) async throws {
        guard matches(data, sha) else { throw ModelBundle.Issue.damaged }
        let folder = try folder(account), url = try file(sha, in: folder)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "prm" && file.lastPathComponent != url.lastPathComponent
            && !current.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// A bundle with its meshes ready to draw.
struct LoadedModel {
    /// Copies share a mesh, unless one is mirrored or stretched.
    struct Shape: Hashable {
        let mesh: Int
        let baked: ModelBundle.Placement?

        init(_ piece: ModelBundle.Piece) {
            mesh = piece.mesh
            baked = piece.placement.isRigid ? nil : piece.placement
        }
    }

    let sha: String
    let bundle: ModelBundle
    let shapes: [Shape: MeshResource]

    /// Reads, shades and uploads the meshes away from the main thread.
    nonisolated static func build(_ data: Data, sha: String) async throws -> LoadedModel {
        let bundle = try ModelBundle(data)
        var shapes: [Shape: MeshResource] = [:]
        for shape in Set(bundle.pieces.map(Shape.init)) where bundle.meshes[shape.mesh].triangles > 0 {
            try Task.checkCancellation()
            let mesh = bundle.meshes[shape.mesh]
            let geometry = bundle.geometry(mesh, baking: shape.baked)
            var descriptor = MeshDescriptor(name: mesh.name)
            descriptor.positions = MeshBuffers.Positions(geometry.positions)
            descriptor.normals = MeshBuffers.Normals(geometry.normals)
            descriptor.primitives = .triangles(geometry.indices)
            shapes[shape] = try await MeshResource(from: [descriptor])
        }
        return LoadedModel(sha: sha, bundle: bundle, shapes: shapes)
    }
}

extension AppModel {
    /// The project's model: already open, saved on this iPhone, or downloaded.
    func loadModel(_ build: Build) async throws -> LoadedModel {
        guard let sha = build.model?.sha256 else { throw PartRunError.rejected }
        if let loadedModel, loadedModel.sha == sha { return loadedModel }
        guard let session else { throw PartRunError.unauthorized }
        var data = await ModelFiles.read(sha, account: session.accountID)
        if data == nil {
            if build.model?.stored == false { throw PartRunError.refused("model_not_stored") }
            let fresh = try await API(session.endpoint.absoluteString).model(project: build.projectID, token: session.token)
            // The agent can replace the model between the last sync and now. The next sync brings its new hash.
            guard ModelFiles.matches(fresh, sha) else {
                Task { await sync() }
                throw ModelBundle.Issue.damaged
            }
            // Signed out while it downloaded: this account's list is gone, and saving would clean up against an empty one.
            guard self.session?.accountID == session.accountID else { throw PartRunError.unauthorized }
            try? await ModelFiles.save(fresh, as: sha, account: session.accountID, keeping: currentModels)
            modelOpened(sha)
            data = fresh
        }
        guard let data else { throw PartRunError.storage }
        let loaded = try await LoadedModel.build(data, sha: sha)
        loadedModel = loaded
        return loaded
    }
}

/// The RealityKit scene. It owns the camera, so a drag redraws the model without redrawing any view.
@MainActor
final class ModelStage {
    let loaded: LoadedModel
    let root = Entity()
    var camera = OrbitCamera()
    /// The view's size in points.
    var size = CGSize.zero
    /// The engineer moved the camera, so layout changes leave it alone.
    var moved = false

    private let eye = PerspectiveCamera()
    /// Each transform survives changes of material, including an explosion in progress.
    private let pieces: [Entity?]
    private var lastLooks: [ModelParts.Look?]?
    private var lastDark: Bool?
    private var materialCache: (dark: Bool, printed: PhysicallyBasedMaterial, bought: PhysicallyBasedMaterial,
                                reference: PhysicallyBasedMaterial, focus: PhysicallyBasedMaterial,
                                waiting: PhysicallyBasedMaterial, faded: PhysicallyBasedMaterial)?
    /// The model's millimetres and Z up, in RealityKit's metres and Y up.
    private static let world = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])

    init(_ loaded: LoadedModel) {
        self.loaded = loaded
        let bundle = loaded.bundle, model = Entity()
        model.transform = Transform(scale: .init(repeating: 0.001), rotation: Self.world)
        pieces = bundle.pieces.map { piece in
            guard loaded.shapes[LoadedModel.Shape(piece)] != nil else { return nil }
            let entity = Entity()
            entity.transform = Self.place(piece, exploded: false)
            model.addChild(entity)
            return entity
        }
        // Lit from over the shoulder, so the side in view is never the dark one.
        let light = DirectionalLight()
        light.light.intensity = 1300
        light.orientation = simd_quatf(angle: -0.5, axis: [1, 0, 0]) * simd_quatf(angle: -0.4, axis: [0, 1, 0])
        eye.addChild(light)
        root.addChild(model)
        root.addChild(eye)
        camera.reach = max(1, bundle.bounds(of: bundle.pieces.indices, exploded: false).radius)
    }

    private static func place(_ piece: ModelBundle.Piece, exploded: Bool) -> Transform {
        let p = piece.placement, offset = p.offset + (exploded ? piece.explode : .zero)
        guard p.isRigid else { return Transform(translation: offset) }
        let turn = simd_float3x3(rows: [p.rows.0, p.rows.1, p.rows.2])
        return Transform(rotation: simd_quatf(turn), translation: offset)
    }

    func explode(_ exploded: Bool, duration: TimeInterval) {
        for (piece, entity) in zip(loaded.bundle.pieces, pieces) where piece.explode != .zero {
            guard let entity else { continue }
            move(entity, to: Self.place(piece, exploded: exploded), duration: duration)
        }
    }

    /// Points the scene's camera where `camera` says, without allocating a throwaway Entity per frame.
    func aim(duration: TimeInterval = 0) {
        let interval = PerfSignpost.begin("ModelAim")
        defer { PerfSignpost.end("ModelAim", interval) }
        let rx = Self.world.act(camera.right)
        let ry = Self.world.act(camera.up)
        let rz = Self.world.act(camera.back)
        let rotation = simd_quatf(simd_float3x3(columns: (rx, ry, rz)))
        let targetTransform = Transform(rotation: rotation, translation: Self.world.act(camera.position) * 0.001)
        eye.camera.fieldOfViewInDegrees = OrbitCamera.fieldOfView * 180 / .pi
        eye.camera.fieldOfViewOrientation = .vertical
        eye.camera.near = max(0.0005, (camera.distance - camera.reach * 3) * 0.001)
        eye.camera.far = (camera.distance + camera.reach * 8) * 0.001
        move(eye, to: targetTransform, duration: duration)
    }

    private func move(_ entity: Entity, to transform: Transform, duration: TimeInterval) {
        entity.stopAllAnimations()
        if duration > 0 {
            entity.move(to: transform, relativeTo: entity.parent, duration: duration, timingFunction: .easeInOut)
        } else {
            entity.transform = transform
        }
    }

    func paint(_ looks: [ModelParts.Look?], dark: Bool) {
        let interval = PerfSignpost.begin("ModelPaint")
        defer { PerfSignpost.end("ModelPaint", interval) }
        let schemeChanged = lastDark != dark
        if !schemeChanged, let previous = lastLooks, previous == looks { return }
        let palette: (dark: Bool, printed: PhysicallyBasedMaterial, bought: PhysicallyBasedMaterial,
                      reference: PhysicallyBasedMaterial, focus: PhysicallyBasedMaterial,
                      waiting: PhysicallyBasedMaterial, faded: PhysicallyBasedMaterial)
        if let cached = materialCache, cached.dark == dark {
            palette = cached
        } else {
            let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            func material(_ color: Color, metallic: Float = 0, opacity: Float? = nil) -> PhysicallyBasedMaterial {
                var result = PhysicallyBasedMaterial()
                result.baseColor = .init(tint: UIColor(color).resolvedColor(with: traits))
                result.roughness = 0.6
                result.metallic = .init(floatLiteral: metallic)
                if let opacity {
                    result.blending = .transparent(opacity: .init(floatLiteral: opacity))
                    // Highlights ignore the opacity and would wash a faint piece out to white.
                    result.specular = 0.0
                    result.roughness = 1.0
                }
                return result
            }
            palette = (
                dark: dark,
                printed: material(Palette.modelPrinted),
                bought: material(Palette.modelBought, metallic: 0.4),
                reference: material(Palette.modelReference),
                focus: material(Palette.action),
                waiting: material(Palette.modelWaiting, opacity: 0.35),
                faded: material(Palette.modelWaiting, opacity: 0.12)
            )
            materialCache = palette
        }
        for (i, entity) in pieces.enumerated() {
            guard let entity else { continue }
            if !schemeChanged, let previous = lastLooks, previous.indices.contains(i), previous[i] == looks[i] {
                continue
            }
            // In the iOS 27.3 simulator, switching between translucent and opaque
            // materials on live meshes left the entire assembly default white.
            // Install a fully configured child, reusing the uploaded mesh.
            entity.children.first?.removeFromParent()
            guard let look = looks[i] else { continue }
            let piece = loaded.bundle.pieces[i]
            guard let mesh = loaded.shapes[LoadedModel.Shape(piece)] else { continue }
            let material: PhysicallyBasedMaterial
            switch look {
            case .solid:
                switch piece.kind {
                case .printed: material = palette.printed
                case .bought: material = palette.bought
                case .reference: material = palette.reference
                }
            case .waiting: material = palette.waiting
            case .focus: material = palette.focus
            case .faded: material = palette.faded
            }
            entity.addChild(ModelEntity(mesh: mesh, materials: [material]))
        }
        lastLooks = looks
        lastDark = dark
    }

    /// The piece under a point of the view. What's pointed out wins over the faint pieces in front of it.
    func piece(at point: CGPoint, looks: [ModelParts.Look?], exploded: Bool) -> Int? {
        let interval = PerfSignpost.begin("ModelRaycast")
        defer { PerfSignpost.end("ModelRaycast", interval) }
        guard size.width > 0, size.height > 0 else { return nil }
        let ray = camera.ray(x: Float(point.x / size.width) * 2 - 1, y: 1 - Float(point.y / size.height) * 2,
                             aspect: Float(size.width / size.height))
        if looks.contains(.focus), let focused = loaded.bundle.hit(ray, exploded: exploded, shown: { looks[$0] == .focus }) {
            return focused
        }
        return loaded.bundle.hit(ray, exploded: exploded) { looks[$0] != nil }
    }
}
