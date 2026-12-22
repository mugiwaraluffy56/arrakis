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
            for await s in link.states { self?.sync = s }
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
            doc.frames = (0..<3).map { i in
                FrameInfo(title: "State \(i + 1)", rect: Rect(x: 60 + Double(i) * 660, y: 120, width: 600, height: 800),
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
        if selectedCanvasId == doc.id { selectedCanvasId = canvases.first?.id }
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
        let margin = 40.0
        let w = Double(info.pixelWidth) * scale, h = Double(info.pixelHeight) * scale
        var doc = CanvasDocument.blank(title: String(title.prefix(60)))
        doc.size = CanvasSize(width: w + margin * 2, height: h + margin * 2)
        doc.base = BaseImageInfo(sha256: sha256Hex(imageData), pixelWidth: info.pixelWidth, pixelHeight: info.pixelHeight,
                                 transform: .scale(scale, tx: margin, ty: margin), capture: capture, elements: elements,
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

    /// Freezes the snapshot locally (durable "Saved on iPad"), then the sync client uploads it.
    func commit(_ doc: CanvasDocument, drawing: PKDrawing, preview: DonePreview, note: String, voiceNote: String?,
                frameId: String?, project: String?) async -> Bool {
        var files: [String: Data] = ["composite.png": preview.png]
        if doc.base != nil, let original = canvasStore.baseImageData(doc) {
            files["original.png"] = (try? ImageTools.inspect(original).mimeType == "image/png") == true
                ? original : (try? ImageTools.pngData(ImageTools.decodeOriented(original))) ?? original
        }
        var shapes = doc.shapes
        // Shapes inside a frame belong to that frame's group.
        for i in shapes.indices where shapes[i].group == nil {
            shapes[i].group = doc.frames.first { Renderer.cg($0.rect).contains(Renderer.cg(shapes[i].bounds)) }?.id
        }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let manifest = SnapshotManifest(
            note: trimmedNote.isEmpty ? nil : trimmedNote, canvas: doc.size, exportRect: preview.exportRect,
            exportScale: preview.scale, replyTo: doc.replyTo, project: project, base: doc.base,
            shapes: shapes.isEmpty ? nil : shapes, inkRegions: Renderer.inkRegions(drawing),
            frames: doc.frames.isEmpty ? nil : doc.frames, selectedFrameId: frameId,
            intent: doc.intent, voiceNote: voiceNote, files: files.mapValues(sha256Hex))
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
