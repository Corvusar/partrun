import Foundation

/// A project's 3D model as the server sends it: welded, quantised meshes and where each copy sits.
/// Millimetres, Z up. The layout is in docs/ledger-api.md. Nothing here needs RealityKit.
struct ModelBundle {
    enum Kind: String, Decodable { case printed, bought, reference }
    enum Issue: Error { case damaged }

    struct Mesh: Decodable, Equatable {
        let name: String
        let vertices: Int
        let triangles: Int
        let origin: [Float]
        let scale: [Float]
        let box: [Float]
        let positions: Int
        let indices: Int
        let indexSize: Int

        var bounds: ModelBounds { .init(low: [box[0], box[2], box[4]], high: [box[1], box[3], box[5]]) }
    }

    /// One copy of a mesh.
    struct Piece: Equatable {
        let mesh: Int
        let name: String
        let kind: Kind
        /// A part number, not an ID: the bundle comes from the repository.
        let part: String?
        /// Hidden in the Inside view.
        let shell: Bool
        let placement: Placement
        let explode: SIMD3<Float>
    }

    /// A 3 × 4 matrix, by rows.
    struct Placement: Equatable, Hashable {
        let rows: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        let offset: SIMD3<Float>

        init(_ v: [Float]) {
            rows = ([v[0], v[1], v[2]], [v[4], v[5], v[6]], [v[8], v[9], v[10]])
            offset = [v[3], v[7], v[11]]
        }

        func turn(_ p: SIMD3<Float>) -> SIMD3<Float> { [rows.0.dot(p), rows.1.dot(p), rows.2.dot(p)] }
        func callAsFunction(_ p: SIMD3<Float>) -> SIMD3<Float> { turn(p) + offset }

        var determinant: Float { rows.0.dot(rows.1.cross(rows.2)) }

        /// Turns without mirroring, stretching or shearing. Anything else is baked into its own mesh.
        var isRigid: Bool {
            abs(determinant - 1) < 1e-3 && abs(rows.0.length - 1) < 1e-3 && abs(rows.1.length - 1) < 1e-3
                && abs(rows.0.dot(rows.1)) < 1e-3 && abs(rows.1.dot(rows.2)) < 1e-3 && abs(rows.0.dot(rows.2)) < 1e-3
        }

        /// The inverse's rows, or nil for a flattened copy.
        var inverse: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)? {
            let d = determinant
            guard abs(d) > 1e-12 else { return nil }
            let a = rows.1.cross(rows.2) / d, b = rows.2.cross(rows.0) / d, c = rows.0.cross(rows.1) / d
            return ([a.x, b.x, c.x], [a.y, b.y, c.y], [a.z, b.z, c.z])
        }

        static func == (a: Placement, b: Placement) -> Bool { a.rows == b.rows && a.offset == b.offset }
        func hash(into hasher: inout Hasher) {
            hasher.combine(rows.0); hasher.combine(rows.1); hasher.combine(rows.2); hasher.combine(offset)
        }
    }

    /// Triangles ready to draw, with a normal per vertex.
    struct Geometry {
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt32] = []
    }

    private struct Manifest: Decodable {
        struct Instance: Decodable {
            let mesh: String
            let name: String
            let kind: Kind
            let part: String?
            let shell: Bool
            let transform: [Float]
            let explode: [Float]
        }

        let format: Int
        let meshes: [Mesh]
        let instances: [Instance]
    }

    let meshes: [Mesh]
    let pieces: [Piece]
    private let data: Data
    private let body: Int

    /// Checks every offset and index first, so drawing can't read past the end.
    init(_ data: Data) throws {
        let data = Data(data)
        guard data.count >= 8, data.prefix(4) == Data("PRM1".utf8) else { throw Issue.damaged }
        let length = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))) }
        let body = (8 + length + 3) / 4 * 4
        guard body <= data.count, let manifest = try? JSONDecoder().decode(Manifest.self, from: data[8..<8 + length]),
              manifest.format == 1 else { throw Issue.damaged }
        let size = data.count - body
        var names = [String: Int]()
        for (i, mesh) in manifest.meshes.enumerated() {
            guard mesh.origin.count == 3, mesh.scale.count == 3, mesh.box.count == 6, mesh.scale.allSatisfy({ $0 > 0 }),
                  mesh.indexSize == 2 || mesh.indexSize == 4, (0...size).contains(mesh.vertices), (0...size).contains(mesh.triangles),
                  (0...size).contains(mesh.positions), (0...size).contains(mesh.indices),
                  mesh.positions + mesh.vertices * 6 <= size, mesh.indices + mesh.triangles * 3 * mesh.indexSize <= size,
                  names.updateValue(i, forKey: mesh.name) == nil else { throw Issue.damaged }
        }
        pieces = try manifest.instances.map { item in
            guard let mesh = names[item.mesh], item.transform.count == 12, item.explode.count == 3 else { throw Issue.damaged }
            return Piece(mesh: mesh, name: item.name, kind: item.kind, part: item.part, shell: item.shell,
                         placement: Placement(item.transform), explode: [item.explode[0], item.explode[1], item.explode[2]])
        }
        meshes = manifest.meshes
        self.data = data
        self.body = body
        for mesh in meshes where !read(mesh, { raw in
            (0..<mesh.triangles * 3).allSatisfy { Self.index(raw, mesh, $0) < mesh.vertices }
        }) { throw Issue.damaged }
    }

    private func read<T>(_ mesh: Mesh, _ work: (UnsafeRawBufferPointer) -> T) -> T {
        data.withUnsafeBytes { work(UnsafeRawBufferPointer(rebasing: $0[body...])) }
    }

    @inline(__always)
    private static func index(_ raw: UnsafeRawBufferPointer, _ mesh: Mesh, _ i: Int) -> Int {
        mesh.indexSize == 2
            ? Int(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: mesh.indices + i * 2, as: UInt16.self)))
            : Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: mesh.indices + i * 4, as: UInt32.self)))
    }

    /// A vertex in the mesh's own 16-bit steps.
    @inline(__always)
    private static func step(_ raw: UnsafeRawBufferPointer, _ mesh: Mesh, _ i: Int) -> SIMD3<Float> {
        let at = mesh.positions + i * 6
        return [Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: Int16.self))),
                Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: at + 2, as: Int16.self))),
                Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: at + 4, as: Int16.self)))]
    }

    /// One mesh, shaded smooth over curves and sharp at edges. `baking` applies a placement that isn't rigid.
    func geometry(_ mesh: Mesh, baking placement: Placement? = nil) -> Geometry {
        let origin = SIMD3<Float>(mesh.origin), scale = SIMD3<Float>(mesh.scale)
        var (positions, indices) = read(mesh) { raw in
            ((0..<mesh.vertices).map { origin + Self.step(raw, mesh, $0) * scale },
             (0..<mesh.triangles * 3).map { UInt32(Self.index(raw, mesh, $0)) })
        }
        if let placement {
            positions = positions.map(placement.turn)
            if placement.determinant < 0 {
                // A mirrored copy would show its inside.
                for i in stride(from: 0, to: indices.count, by: 3) { indices.swapAt(i + 1, i + 2) }
            }
        }
        return Self.shade(positions, indices)
    }

    /// Faces that meet at less than about 35° share a normal. Sharper edges keep one each.
    static func shade(_ positions: [SIMD3<Float>], _ indices: [UInt32]) -> Geometry {
        let faces = indices.count / 3
        // Area-weighted, so slivers from the CAD mesh don't pull a flat face's shading.
        var weighted = [SIMD3<Float>](repeating: .zero, count: faces), unit = weighted
        var starts = [Int](repeating: 0, count: positions.count + 1)
        for f in 0..<faces {
            let a = positions[Int(indices[f * 3])], b = positions[Int(indices[f * 3 + 1])], c = positions[Int(indices[f * 3 + 2])]
            weighted[f] = (b - a).cross(c - a)
            unit[f] = weighted[f].normalized
            for k in 0..<3 { starts[Int(indices[f * 3 + k]) + 1] += 1 }
        }
        for v in 0..<positions.count { starts[v + 1] += starts[v] }
        var corners = [Int](repeating: 0, count: indices.count), next = starts
        for (corner, vertex) in indices.enumerated() {
            corners[next[Int(vertex)]] = corner
            next[Int(vertex)] += 1
        }
        var out = Geometry(indices: indices)
        out.positions.reserveCapacity(positions.count * 2)
        out.normals.reserveCapacity(positions.count * 2)
        for v in 0..<positions.count {
            let around = corners[starts[v]..<starts[v + 1]]
            let first = out.normals.count
            for corner in around {
                let own = unit[corner / 3]
                var sum = SIMD3<Float>.zero
                for other in around where own.dot(unit[other / 3]) > 0.82 { sum += weighted[other / 3] }
                let normal = sum == .zero ? own : sum.normalized
                if let same = (first..<out.normals.count).first(where: { out.normals[$0].dot(normal) > 0.9995 }) {
                    out.indices[corner] = UInt32(same)
                } else {
                    out.indices[corner] = UInt32(out.normals.count)
                    out.positions.append(positions[v])
                    out.normals.append(normal)
                }
            }
        }
        return out
    }

    func bounds(of piece: Piece, exploded: Bool) -> ModelBounds {
        let box = meshes[piece.mesh].bounds, shift = exploded ? piece.explode : .zero
        return (0..<8).reduce(ModelBounds.none) { result, corner in
            let p = SIMD3<Float>(corner & 1 == 0 ? box.low.x : box.high.x, corner & 2 == 0 ? box.low.y : box.high.y,
                                 corner & 4 == 0 ? box.low.z : box.high.z)
            return result.including(piece.placement(p) + shift)
        }
    }

    func bounds(of indices: some Sequence<Int>, exploded: Bool) -> ModelBounds {
        indices.reduce(.none) { $0.union(bounds(of: pieces[$1], exploded: exploded)) }
    }

    /// The nearest piece a ray meets, out of those shown.
    func hit(_ ray: ModelRay, exploded: Bool, shown: (Int) -> Bool) -> Int? {
        var nearest = Float.infinity, result: Int?
        for (i, piece) in pieces.enumerated() where shown(i) {
            guard let inverse = piece.placement.inverse else { continue }
            let mesh = meshes[piece.mesh], scale = SIMD3<Float>(mesh.scale)
            let start = ray.origin - piece.placement.offset - (exploded ? piece.explode : .zero)
            func local(_ v: SIMD3<Float>) -> SIMD3<Float> { [inverse.0.dot(v), inverse.1.dot(v), inverse.2.dot(v)] }
            // In the mesh's 16-bit steps. The distance along the ray stays the same.
            let from = (local(start) - SIMD3<Float>(mesh.origin)) / scale, along = local(ray.direction) / scale
            let box = mesh.bounds, middle = SIMD3<Float>(mesh.origin)
            guard Self.enters((box.low - middle) / scale, (box.high - middle) / scale, from, along) < nearest else { continue }
            let distance = read(mesh) { raw in
                var best = Float.infinity
                for t in 0..<mesh.triangles {
                    let a = Self.step(raw, mesh, Self.index(raw, mesh, t * 3))
                    let ab = Self.step(raw, mesh, Self.index(raw, mesh, t * 3 + 1)) - a
                    let ac = Self.step(raw, mesh, Self.index(raw, mesh, t * 3 + 2)) - a
                    let p = along.cross(ac), det = ab.dot(p)
                    guard det != 0 else { continue }
                    let s = from - a, u = s.dot(p) / det
                    guard u >= 0, u <= 1 else { continue }
                    let q = s.cross(ab), v = along.dot(q) / det
                    guard v >= 0, u + v <= 1 else { continue }
                    let d = ac.dot(q) / det
                    if d > 0, d < best { best = d }
                }
                return best
            }
            if distance < nearest { nearest = distance; result = i }
        }
        return result
    }

    /// How far along the ray it enters a box, or infinity when it misses.
    private static func enters(_ low: SIMD3<Float>, _ high: SIMD3<Float>, _ from: SIMD3<Float>, _ along: SIMD3<Float>) -> Float {
        var near: Float = 0, far = Float.infinity
        for axis in 0..<3 {
            if along[axis] == 0 {
                if from[axis] < low[axis] || from[axis] > high[axis] { return .infinity }
                continue
            }
            let a = (low[axis] - from[axis]) / along[axis], b = (high[axis] - from[axis]) / along[axis]
            near = max(near, min(a, b))
            far = min(far, max(a, b))
        }
        return near <= far ? near : .infinity
    }
}

struct ModelRay {
    let origin: SIMD3<Float>
    let direction: SIMD3<Float>
}

struct ModelBounds: Equatable {
    var low: SIMD3<Float>
    var high: SIMD3<Float>

    static let none = ModelBounds(low: .init(repeating: .infinity), high: .init(repeating: -.infinity))
    var isEmpty: Bool { low.x > high.x }
    var center: SIMD3<Float> { (low + high) / 2 }
    var radius: Float { (high - low).length / 2 }

    func including(_ p: SIMD3<Float>) -> ModelBounds { .init(low: pointwiseMin(low, p), high: pointwiseMax(high, p)) }
    func union(_ other: ModelBounds) -> ModelBounds {
        .init(low: pointwiseMin(low, other.low), high: pointwiseMax(high, other.high))
    }
}

/// Looks at a point from around it. Angles in radians, distances in the model's millimetres.
struct OrbitCamera: Equatable {
    var target = SIMD3<Float>.zero
    var yaw: Float = -.pi / 3
    var pitch: Float = .pi / 7
    var distance: Float = 500
    /// The model's radius, which limits zooming.
    var reach: Float = 100

    /// Across the view's height.
    static let fieldOfView: Float = 35 * .pi / 180

    var back: SIMD3<Float> { [cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch)] }
    var right: SIMD3<Float> { [-sin(yaw), cos(yaw), 0] }
    var up: SIMD3<Float> { back.cross(right) }
    var position: SIMD3<Float> { target + back * distance }

    /// Half the view's height at the target, in millimetres.
    private var halfHeight: Float { distance * tan(Self.fieldOfView / 2) }

    /// A drag across the whole view turns the model about half way round.
    mutating func orbit(x: Float, y: Float, height: Float) {
        guard height > 0 else { return }
        yaw -= x / height * .pi * 1.2
        // Short of straight up and down, where turning would flip.
        pitch = min(1.5, max(-1.5, pitch + y / height * .pi * 1.2))
    }

    /// The point under the fingers stays under them.
    mutating func pan(x: Float, y: Float, height: Float) {
        guard height > 0 else { return }
        let step = halfHeight * 2 / height
        target += (up * y - right * x) * step
    }

    mutating func zoom(by factor: Float) {
        guard factor > 0, factor.isFinite else { return }
        distance = min(reach * 12, max(reach * 0.05, distance / factor))
    }

    /// Fits the box in the view, keeping the angle. `covered` is how much of the height a card hides at the bottom.
    mutating func frame(_ bounds: ModelBounds, aspect: Float, covered: Float = 0) {
        guard !bounds.isEmpty, aspect > 0 else { return }
        let vertical = tan(Self.fieldOfView / 2), across = vertical * aspect, hidden = min(0.7, max(0, covered))
        // Tiny parts keep some of their surroundings in view.
        let half = pointwiseMax((bounds.high - bounds.low) / 2, .init(repeating: reach * 0.04))
        distance = (0..<8).reduce(0) { far, i in
            let corner = half * SIMD3<Float>(i & 1 == 0 ? 1 : -1, i & 2 == 0 ? 1 : -1, i & 4 == 0 ? 1 : -1)
            let near = corner.dot(back), side = abs(corner.dot(right)) / across, rise = corner.dot(up) / vertical
            // Raised by the card's share, a corner stays below the top edge and above the card.
            return max(far, near + side, (near + rise) / (1 - hidden), ((1 - 2 * hidden) * near - rise) / (1 - hidden))
        } * 1.08
        target = bounds.center - up * (halfHeight * hidden)
    }

    /// The ray through a point of the view, from -1 to 1 left to right and bottom to top.
    func ray(x: Float, y: Float, aspect: Float) -> ModelRay {
        let half = tan(Self.fieldOfView / 2)
        return ModelRay(origin: position, direction: (right * (x * half * aspect) + up * (y * half) - back).normalized)
    }

    /// Where a point lands in the view, in the same range as `ray`.
    func project(_ p: SIMD3<Float>, aspect: Float) -> SIMD2<Float> {
        let v = p - position, depth = -v.dot(back), half = tan(Self.fieldOfView / 2)
        return [v.dot(right) / (depth * half * aspect), v.dot(up) / (depth * half)]
    }
}

enum ModelView: String, CaseIterable, Hashable { case assembled, exploded, internals }

/// Track the last material even while a shell is hidden. Showing it again
/// normally needs only a visibility change.
struct ModelPieceState {
    private var visible = true
    private var material: ModelParts.Look?
    private var dark = false
    private var exploded = false

    mutating func update(look: ModelParts.Look?, dark: Bool, exploded: Bool)
        -> (visibility: Bool, repaint: Bool, move: Bool) {
        let visibility = visible != (look != nil)
        let repaint = look != nil && (material != look || self.dark != dark)
        let move = self.exploded != exploded
        visible = look != nil
        self.exploded = exploded
        if repaint {
            material = look
            self.dark = dark
        }
        return (visibility, repaint, move)
    }
}

/// What the model view points out.
enum ModelFocus: Hashable {
    case step(String), plate(String), part(Part.ID)
    /// A piece with no part in the catalog, such as a placeholder for a bought module.
    case piece(Int)
}

/// The model read against a project's parts: which piece is which part, and what isn't printed yet.
struct ModelParts: Equatable {
    enum Look: Equatable { case solid, waiting, focus, faded }

    let bundleParts: [Part.ID?]
    /// Printed copies that don't exist yet. Copies count in the order the bundle lists them.
    let waiting: Set<Int>

    init(_ bundle: ModelBundle, shop: Workshop, catalog: [Part]) {
        func line(_ part: Part) -> Part.Requirement? { part.requirements.first { $0.project == shop.project } }
        var byCode = [String: Part]()
        // This project's own part wins when the catalog has the number twice.
        for part in catalog where byCode[part.code.lowercased()].map({ line($0) == nil && line(part) != nil }) ?? true {
            byCode[part.code.lowercased()] = part
        }
        let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let byMesh = Dictionary(shop.build.plan.parts.compactMap { spec in spec.mesh.map { ($0, spec.partID) } },
                                uniquingKeysWith: { a, _ in a })
        var used = [Part.ID: Int](), waiting = Set<Int>()
        bundleParts = bundle.pieces.enumerated().map { i, piece in
            let part = piece.part.flatMap { byCode[$0.lowercased()] } ?? byMesh[bundle.meshes[piece.mesh].name].flatMap { byID[$0] }
            guard let part else { return nil }
            if piece.kind == .printed, let line = line(part) {
                used[part.id, default: 0] += 1
                if used[part.id]! > line.held { waiting.insert(i) }
            }
            return part.id
        }
        self.waiting = waiting
    }

    func pieces(_ focus: ModelFocus?, in shop: Workshop) -> Set<Int> {
        let parts: Set<Part.ID>
        switch focus {
        case nil: return []
        case .piece(let i): return [i]
        case .part(let id): parts = [id]
        case .step(let id): parts = Set(shop.build.plan.steps.first { $0.id == id }?.parts ?? [])
        case .plate(let id): parts = Set(shop.build.plan.plates.first { $0.id == id }?.items.map(\.partID) ?? [])
        }
        return Set(bundleParts.indices.filter { i in bundleParts[i].map(parts.contains) ?? false })
    }

    /// How to draw each piece, or nil to leave it out.
    func looks(_ bundle: ModelBundle, view: ModelView, focus: Set<Int>) -> [Look?] {
        bundle.pieces.enumerated().map { i, piece in
            if focus.contains(i) { return .focus }
            if view == .internals, piece.shell { return nil }
            if !focus.isEmpty { return .faded }
            return waiting.contains(i) ? .waiting : .solid
        }
    }
}

extension SIMD3 where Scalar == Float {
    init(_ v: [Float]) { self.init(v[0], v[1], v[2]) }
    @inline(__always) func dot(_ o: Self) -> Float { x * o.x + y * o.y + z * o.z }
    @inline(__always) func cross(_ o: Self) -> Self { [y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x] }
    var length: Float { dot(self).squareRoot() }
    var normalized: Self { let l = length; return l > 0 ? self / l : .zero }
}
