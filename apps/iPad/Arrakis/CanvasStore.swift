import ArrakisCore
import Foundation
import PencilKit

/// Editable canvas on the iPad. Ink lives separately as PencilKit data (`drawing.data`).
struct CanvasDocument: Codable, Identifiable, Hashable {
    /// Everything that changes the rendered canvas (viewport and timestamps excluded); drives live sync.
    var liveContent: CanvasDocument {
        var d = self
        d.zoom = nil
        d.offset = nil
        d.updatedAt = .distantPast
        return d
    }

    var id: String
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var size: CanvasSize
    /// Locked base image (agent screenshot or import). File: `base.<ext>` in the canvas folder.
    var base: BaseImageInfo?
    var baseFileName: String?
    var shapes: [Shape]
    var frames: [FrameInfo]
    /// "layout" or "storyboard".
    var intent: String
    var replyTo: String?
    var project: String?
    var note: String
    var lastSnapshotId: String?
    var zoom: Double?
    var offset: [Double]?

    /// New canvases are large and open at their center, so there is room in every direction.
    static let blankSize = CanvasSize(width: 8192, height: 8192)
    static let growMargin = 1500.0
    static let growBy = 4000.0


    /// How the canvas must grow so content stays `growMargin` from every edge: `dx`/`dy` is room added on the
    /// left/top (content moves by that much), `size` the new total size. Nil if no growth is needed.
    func growth(inkBounds: CGRect?) -> (dx: Double, dy: Double, size: CanvasSize)? {
        var far = Renderer.layerRect(self)
        if let ink = inkBounds, !ink.isNull, !ink.isEmpty { far = far.map { $0.union(ink) } ?? ink }
        guard let far else { return nil }
        let dx = far.minX < Self.growMargin ? Self.growBy : 0
        let dy = far.minY < Self.growMargin ? Self.growBy : 0
        var w = size.width + dx, h = size.height + dy
        if far.maxX + dx > w - Self.growMargin { w = far.maxX + dx + Self.growBy }
        if far.maxY + dy > h - Self.growMargin { h = far.maxY + dy + Self.growBy }
        return dx == 0 && dy == 0 && w == size.width && h == size.height ? nil : (dx, dy, CanvasSize(width: w, height: h))
    }

    /// Moves every non-ink layer and the saved viewport by (dx, dy) canvas points. Ink is moved by the caller
    /// (`PKDrawing.transformed`), since it lives in its own file.
    mutating func shift(dx: Double, dy: Double) {
        guard dx != 0 || dy != 0 else { return }
        base?.transform.tx += dx
        base?.transform.ty += dy
        for i in frames.indices {
            frames[i].rect.x += dx
            frames[i].rect.y += dy
        }
        for i in shapes.indices {
            if shapes[i].from.count == 2 { shapes[i].from[0] += dx; shapes[i].from[1] += dy }
            if shapes[i].to.count == 2 { shapes[i].to[0] += dx; shapes[i].to[1] += dy }
        }
        if let o = offset, o.count == 2 {
            let z = zoom ?? 1
            offset = [o[0] + dx * z, o[1] + dy * z]
        }
    }

    static func blank(title: String) -> CanvasDocument {
        CanvasDocument(id: UUID().uuidString, title: title, createdAt: Date(), updatedAt: Date(), size: blankSize,
                       base: nil, baseFileName: nil, shapes: [], frames: [], intent: "layout", replyTo: nil,
                       project: nil, note: "", lastSnapshotId: nil, zoom: nil, offset: nil)
    }

    var isStoryboard: Bool { intent == "storyboard" }
}

/// Atomic per-canvas folders under Application Support/canvases.
struct CanvasStore: Sendable {
    let root: URL

    init(root: URL) { self.root = root }

    func folder(_ id: String) throws -> URL {
        guard isValidID(id) else { throw ArrakisError.invalidID(id) }
        return root.appendingPathComponent(id.lowercased(), isDirectory: true)
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        AtomicFile.cleanLeftovers(in: root)
    }

    func list() -> [CanvasDocument] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.compactMap { try? load($0) }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func load(_ id: String) throws -> CanvasDocument {
        let data = try Data(contentsOf: try folder(id).appendingPathComponent("canvas.json"))
        return try ArrakisJSON.decoder().decode(CanvasDocument.self, from: data)
    }

    func save(_ doc: CanvasDocument) throws {
        let dir = try folder(doc.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        AtomicFile.cleanLeftovers(in: dir)
        try AtomicFile.write(try ArrakisJSON.encoder().encode(doc), to: dir.appendingPathComponent("canvas.json"))
    }

    func loadDrawing(_ id: String) -> PKDrawing {
        guard let url = try? folder(id).appendingPathComponent("drawing.data"),
              let data = try? Data(contentsOf: url), let d = try? PKDrawing(data: data) else { return PKDrawing() }
        return d
    }

    func saveDrawing(_ drawing: PKDrawing, id: String) throws {
        try AtomicFile.write(drawing.dataRepresentation(), to: try folder(id).appendingPathComponent("drawing.data"))
    }

    func baseImageData(_ doc: CanvasDocument) -> Data? {
        guard let name = doc.baseFileName, isAllowedPayloadName(name), let dir = try? folder(doc.id) else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent(name))
    }

    func saveBaseImage(_ data: Data, ext: String, id: String) throws -> String {
        let name = "base.\(ext)"
        try AtomicFile.write(data, to: try folder(id).appendingPathComponent(name))
        return name
    }

    func delete(_ id: String) throws {
        try FileManager.default.removeItem(at: try folder(id))
    }
}
