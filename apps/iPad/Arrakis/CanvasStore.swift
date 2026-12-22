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

    static let blankSize = CanvasSize(width: 2048, height: 1536)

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
