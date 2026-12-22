import ArrakisClient
import ArrakisCore
import ArrakisProtocol
import Foundation
import Observation
import PencilKit
import UIKit

/// App-wide state on the iPad: sync link, pairing, canvases.
@MainActor @Observable
final class AppModel {
    private(set) var sync: ClientState = ClientState()
    private(set) var canvases: [CanvasDocument] = []
    private(set) var pairing: PairingPayload?
    var selectedCanvasId: String?
    var alert: String?

    let link: SyncClient
    let canvasStore: CanvasStore
    private let keychain = KeychainStore(service: "dev.arrakis.pad")
    private var observeTask: Task<Void, Never>?
    /// Downloaded inbox IDs already seen, so only images arriving while the app runs open automatically.
    private var knownDownloads: Set<String>?
    private var liveTask: Task<Void, Never>?
    /// Decoded base image and its PNG bytes for the canvas being streamed, so each live frame doesn't re-read disk.
    private var liveBase: (id: String, image: UIImage?, png: Data?)?

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Arrakis", isDirectory: true)
        canvasStore = CanvasStore(root: base.appendingPathComponent("canvases", isDirectory: true))
        link = SyncClient(store: ClientStore(root: base.appendingPathComponent("sync", isDirectory: true)),
                           deviceName: UIDevice.current.name)
    }

    func launch() async {
        do {
            try canvasStore.prepare()
            try await link.setup()
        } catch {
            alert = "Storage problem: \(error.localizedDescription)"
        }
        canvases = canvasStore.list()
        if canvases.isEmpty { _ = newCanvas() }
        selectedCanvasId = selectedCanvasId ?? canvases.first?.id
        do {
            if let data = try keychain.data("pairing"), let text = String(data: data, encoding: .utf8) {
                pairing = try PairingPayload.decode(text)
            }
        } catch {
            alert = "Saved pairing is unreadable; pair again. (\(error.localizedDescription))"
        }
        await link.setPairing(pairing)
        observeTask = Task { [weak self, link] in
            for await s in link.states { self?.receive(s) }
        }
    }

    private func receive(_ s: ClientState) {
        let downloaded = Set(s.inbox.filter(\.isDownloaded).map(\.id))
        if let known = knownDownloads,
           let fresh = s.inbox.filter({ downloaded.subtracting(known).contains($0.id) && $0.openedAt == nil && $0.canvasId == nil })
               .max(by: { $0.manifest.createdAt < $1.manifest.createdAt }) {
            // The agent just sent this: put it on screen right away (newest only if several land together).
            sync = s
            openForReview(fresh)
        }
        knownDownloads = downloaded
        sync = s
    }

    // MARK: Agent annotations

    /// Canvases whose agent marks the user hid this session.
    var hiddenAgentLayers: Set<String> = []

    /// The agent's marks for a canvas, nil when there are none.
    func agentLayer(_ canvasId: String) -> AgentLayer? {
        sync.agentLayers[canvasId].flatMap { $0.marks.isEmpty ? nil : $0 }
    }

    func clearAgentLayer(_ canvasId: String) async {
        do { try await link.clearAgentLayer(canvasId: canvasId) } catch {
            alert = "Could not remove the agent's marks: \(error.localizedDescription)"
        }
    }

    /// The canvas grew left/up and its content moved: the agent's marks move with it.
    func shiftAgentLayer(_ canvasId: String, dx: Double, dy: Double) async {
        do { try await link.shiftAgentLayer(canvasId: canvasId, dx: dx, dy: dy) } catch {
            alert = "Could not move the agent's marks with the canvas: \(error.localizedDescription)"
        }
    }

    func foreground() async { await link.start() }
    func background() async { await link.stop() }

    // MARK: Pairing

    func pair(with code: String) async -> Bool {
        do {
            let p = try PairingPayload.decode(code)
            try keychain.set(Data(try p.encodedString().utf8), for: "pairing")
            pairing = p
            await link.setPairing(p)
            await link.start()
            return true
        } catch {
            alert = error.localizedDescription
            return false
        }
    }

    func forgetMac() async {
        do { try keychain.delete("pairing") } catch { alert = error.localizedDescription }
        pairing = nil
        await link.setPairing(nil)
    }

    // MARK: Canvases

    @discardableResult
    func newCanvas(storyboard: Bool = false) -> CanvasDocument {
        var doc = CanvasDocument.blank(title: storyboard ? "Storyboard \(canvases.count + 1)" : "Sketch \(canvases.count + 1)")
        if storyboard {
            doc.intent = "storyboard"
            // Three 600×800 steps, 60 pt apart, centered on the canvas (where it opens).
            let x0 = doc.size.width / 2 - (3 * 600 + 2 * 60) / 2, y0 = doc.size.height / 2 - 400
            doc.frames = (0..<3).map { i in
                FrameInfo(title: "State \(i + 1)", rect: Rect(x: x0 + Double(i) * 660, y: y0, width: 600, height: 800),
                          order: i, durationMs: i == 0 ? 0 : 250, easing: i == 0 ? nil : "easeInOut")
            }
        }
        persist(doc)
        selectedCanvasId = doc.id
        return doc
    }

    func persist(_ doc: CanvasDocument) {
        do {
            try canvasStore.save(doc)
        } catch {
            alert = "Could not save \(doc.title): \(error.localizedDescription)"
        }
        canvases.removeAll { $0.id == doc.id }
        canvases.insert(doc, at: 0)
    }

    func delete(_ doc: CanvasDocument) {
        do { try canvasStore.delete(doc.id) } catch { alert = error.localizedDescription }
        canvases.removeAll { $0.id == doc.id }
        if canvases.isEmpty { newCanvas() } // the app always shows a canvas
        else if selectedCanvasId == doc.id { selectedCanvasId = canvases.first?.id }
    }

    /// Opens an inbox image as a new review canvas (or returns the one already made for it).
    @discardableResult
    func openForReview(_ item: InboxItem) -> Bool {
        if let existing = item.canvasId, canvases.contains(where: { $0.id == existing }) {
            selectedCanvasId = existing
            return true
        }
        do {
            let url = try link.store.inboxImageURL(item)
            let data = try Data(contentsOf: url)
            let info = try ImageTools.inspect(data)
            let doc = try makeReviewCanvas(imageData: data, info: info, title: item.manifest.message ?? "Review",
                                           capture: item.manifest.capture, elements: item.manifest.elements,
                                           sourceImageId: item.id, project: item.manifest.project)
            Task {
                do { try await link.markOpened(item.id, canvasId: doc.id) } catch {
                    alert = "Opened, but could not mark as read: \(error.localizedDescription)"
                }
            }
            return true
        } catch {
            alert = "Cannot open image: \(error.localizedDescription)"
            return false
        }
    }

    /// Imports a photo/file as a locked base layer (EXIF orientation normalized once here).
    func importImage(_ raw: Data) {
        do {
            let oriented = try ImageTools.pngData(try ImageTools.decodeOriented(raw))
            let info = try ImageTools.inspect(oriented)
            _ = try makeReviewCanvas(imageData: oriented, info: info, title: "Imported image", capture: nil,
                                     elements: nil, sourceImageId: nil, project: nil)
        } catch {
            alert = "Cannot import image: \(error.localizedDescription)"
        }
    }

    private func makeReviewCanvas(imageData: Data, info: ImageInfo, title: String, capture: CaptureInfo?,
                                  elements: [ElementBox]?, sourceImageId: String?, project: String?) throws -> CanvasDocument {
        // 1 canvas point = 1 CSS pixel when DPR is known, else fit large images to ~1600 pt wide.
        let scale: Double = if let dpr = capture?.dpr, dpr > 0 { 1 / dpr }
            else { info.pixelWidth > 1600 ? 1600 / Double(info.pixelWidth) : 1 }
        let w = Double(info.pixelWidth) * scale, h = Double(info.pixelHeight) * scale
        var doc = CanvasDocument.blank(title: String(title.prefix(60)))
        // Image centered on a canvas with room around it for notes in every direction.
        let room = CanvasDocument.growBy
        doc.size = CanvasSize(width: max(doc.size.width, w + room * 2), height: max(doc.size.height, h + room * 2))
        let tx = ((doc.size.width - w) / 2).rounded(), ty = ((doc.size.height - h) / 2).rounded()
        doc.base = BaseImageInfo(sha256: sha256Hex(imageData), pixelWidth: info.pixelWidth, pixelHeight: info.pixelHeight,
                                 transform: .scale(scale, tx: tx, ty: ty), capture: capture, elements: elements,
                                 sourceImageId: sourceImageId)
        try canvasStore.save(doc)
        doc.baseFileName = try canvasStore.saveBaseImage(imageData, ext: info.fileExtension, id: doc.id)
        doc.replyTo = sourceImageId
        doc.project = project
        persist(doc)
        selectedCanvasId = doc.id
        return doc
    }

    // MARK: Done

    struct DonePreview {
        var png: Data
        var exportRect: Rect
        var scale: Double
    }

    func preview(_ doc: CanvasDocument, drawing: PKDrawing, frameId: String?) -> DonePreview {
        let rect: Rect = frameId.flatMap { id in doc.frames.first { $0.id == id }?.rect } ?? Renderer.contentRect(doc, drawing: drawing)
        let scale = Renderer.exportScale(doc, rect: rect)
        let base = canvasStore.baseImageData(doc).flatMap(UIImage.init(data:))
        return DonePreview(png: Renderer.renderPNG(doc, drawing: drawing, baseImage: base, exportRect: rect, scale: scale),
                           exportRect: rect, scale: scale)
    }

    /// Original screenshot as PNG (the format `get_sketch` returns), converted once if it was imported as JPEG.
    private static func originalPNG(_ data: Data?) -> Data? {
        guard let data else { return nil }
        return (try? ImageTools.inspect(data).mimeType == "image/png") == true
            ? data : (try? ImageTools.pngData(ImageTools.decodeOriented(data))) ?? data
    }

    /// Manifest + payload for a rendered canvas. Shared by Done (durable) and live streaming.
    nonisolated static func snapshot(_ doc: CanvasDocument, drawing: PKDrawing, png: Data, exportRect: Rect, scale: Double,
                                     original: Data?, note: String, frameId: String?, project: String?,
                                     viewport: Rect?)
        -> (manifest: SnapshotManifest, files: [String: Data]) {
        var files: [String: Data] = ["composite.png": png]
        if doc.base != nil, let original { files["original.png"] = original }
        var shapes = doc.shapes
        // Shapes inside a frame belong to that frame's group.
        for i in shapes.indices where shapes[i].group == nil {
            shapes[i].group = doc.frames.first { Renderer.cg($0.rect).contains(Renderer.cg(shapes[i].bounds)) }?.id
        }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        var manifest = SnapshotManifest(
            note: trimmedNote.isEmpty ? nil : trimmedNote, canvas: doc.size, exportRect: exportRect,
            exportScale: scale, replyTo: doc.replyTo, project: project, base: doc.base,
            shapes: shapes.isEmpty ? nil : shapes, inkRegions: Renderer.inkRegions(drawing),
            frames: doc.frames.isEmpty ? nil : doc.frames, selectedFrameId: frameId,
            intent: doc.intent, files: files.mapValues(sha256Hex), canvasId: doc.id, viewport: viewport,
            strokes: strokeInfo(drawing))
        // The manifest travels in one 256 KB control frame: drop the oldest stroke metadata until it fits with room to spare.
        while let strokes = manifest.strokes, !strokes.isEmpty,
              ((try? ArrakisJSON.encoder().encode(manifest).count) ?? .max) > 180_000 {
            let kept = strokes.suffix(strokes.count / 2)
            manifest.strokes = kept.isEmpty ? nil : Array(kept)
        }
        return (manifest, files)
    }

    /// Per-stroke metadata in drawing order: lets the agent number marks and ask for what is new since it last looked.
    nonisolated static func strokeInfo(_ drawing: PKDrawing) -> [StrokeInfo]? {
        let light = UITraitCollection(userInterfaceStyle: .light)
        let infos: [StrokeInfo] = drawing.strokes.suffix(SnapshotStore.maxStrokes).compactMap { stroke in
            let b = stroke.renderBounds
            guard !b.isNull, !b.isInfinite, b.width.isFinite, b.height.isFinite else { return nil }
            let created = stroke.path.creationDate
            let tool: String = switch stroke.ink.inkType {
            case .pen: "pen"
            case .marker: "marker"
            case .pencil: "pencil"
            default: stroke.ink.inkType.rawValue.split(separator: ".").last.map(String.init) ?? "ink"
            }
            var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0, a: CGFloat = 0
            stroke.ink.color.resolvedColor(with: light).getRed(&r, green: &g, blue: &bl, alpha: &a)
            let hex = String(format: "#%02x%02x%02x", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((bl * 255).rounded()))
            return StrokeInfo(id: "\(stroke.randomSeed)-\(Int64(created.timeIntervalSince1970 * 1000))",
                              bounds: Rect(x: b.minX.rounded(.down), y: b.minY.rounded(.down),
                                           width: b.width.rounded(.up), height: b.height.rounded(.up)),
                              createdAt: created, tool: tool, color: hex)
        }
        return infos.isEmpty ? nil : infos
    }

    /// Live mode: renders the whole canvas off the main thread and streams it to the Mac. Newest wins;
    /// a render still running for an older state is cancelled.
    func pushLive(_ doc: CanvasDocument, drawing: PKDrawing, viewport: Rect?) {
        guard pairing != nil else { return }
        guard !drawing.strokes.isEmpty || !doc.shapes.isEmpty || !doc.frames.isEmpty || doc.base != nil else { return }
        if liveBase?.id != doc.id {
            let data = canvasStore.baseImageData(doc)
            liveBase = (doc.id, data.flatMap(UIImage.init(data:)), Self.originalPNG(data))
        }
        let baseImage = liveBase?.image, original = liveBase?.png
        liveTask?.cancel()
        liveTask = Task.detached(priority: .userInitiated) { [link] in
            let rect = Renderer.contentRect(doc, drawing: drawing)
            let scale = Renderer.exportScale(doc, rect: rect)
            let png = Renderer.renderPNG(doc, drawing: drawing, baseImage: baseImage, exportRect: rect, scale: scale)
            guard !Task.isCancelled else { return }
            let snap = AppModel.snapshot(doc, drawing: drawing, png: png, exportRect: rect, scale: scale, original: original,
                                         note: doc.note, frameId: nil, project: doc.project, viewport: viewport)
            await link.pushLive(snap.manifest, files: snap.files)
        }
    }

    var isLive: Bool {
        guard isConnected, let t = sync.liveSyncedAt else { return false }
        return Date().timeIntervalSince(t) < 120
    }

    /// Freezes the snapshot locally (durable "Saved on iPad"), then the sync client uploads it.
    func commit(_ doc: CanvasDocument, drawing: PKDrawing, preview: DonePreview, note: String,
                frameId: String?, project: String?, viewport: Rect?) async -> Bool {
        let (manifest, files) = Self.snapshot(doc, drawing: drawing, png: preview.png, exportRect: preview.exportRect,
                                              scale: preview.scale, original: Self.originalPNG(canvasStore.baseImageData(doc)),
                                              note: note, frameId: frameId, project: project, viewport: viewport)
        do {
            try await link.commit(manifest, files: files)
            var updated = doc
            updated.lastSnapshotId = manifest.snapshotId
            updated.note = ""
            updated.project = project
            updated.updatedAt = Date()
            persist(updated)
            return true
        } catch {
            alert = "Could not save the snapshot: \(error.localizedDescription)"
            return false
        }
    }

    func status(of snapshotId: String?) -> HistoryItem.Status? {
        guard let snapshotId else { return nil }
        return sync.history.first { $0.id == snapshotId }?.status
    }

    var connectionText: String {
        switch sync.connection {
        case .unpaired: "Not paired"
        case .connecting: "Connecting…"
        case .connected(let name): "Connected to \(name)"
        case .offline(let reason): reason.map { "Offline: \($0)" } ?? "Mac offline"
        }
    }

    var isConnected: Bool {
        if case .connected = sync.connection { return true }
        return false
    }
}
