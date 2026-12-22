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

    /// The canvas grows right/down when content comes within `growMargin` of an edge; nil if no growth is needed.
    /// shortcut: grows right and down only (left/top would mean shifting every coordinate); new canvases start
    /// centered with 4000 pt of room on each side. Add a coordinate shift if people run out of room up or left.
    func grownSize(inkBounds: CGRect?) -> CanvasSize? {
        var far = Renderer.layerRect(self)
        if let ink = inkBounds, !ink.isNull, !ink.isEmpty { far = far.map { $0.union(ink) } ?? ink }
        guard let far else { return nil }
        var w = size.width, h = size.height
        if far.maxX > w - Self.growMargin { w = far.maxX + Self.growBy }
        if far.maxY > h - Self.growMargin { h = far.maxY + Self.growBy }
        return w == size.width && h == size.height ? nil : CanvasSize(width: w, height: h)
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
