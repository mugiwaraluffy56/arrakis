import ArrakisCore
import CoreGraphics
import Foundation
import MCP
import Testing
@testable import ArrakisMCP

@Suite struct MCPToolTests {
    static func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("arrakis-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func png(_ w: Int, _ h: Int) throws -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return try ImageTools.pngData(ctx.makeImage()!)
    }

    /// Connects a real MCP client to the server over the SDK's in-memory transport.
    static func connect(_ tools: SketchTools) async throws -> (Client, Server) {
        let server = await ArrakisMCPServer.make(tools: tools, version: "test")
        let (ct, st) = await InMemoryTransport.makePair()
        try await server.start(transport: st)
        let client = Client(name: "test", version: "1")
        _ = try await client.connect(transport: ct)
        return (client, server)
    }

    static func commit(_ storage: ArrakisStorage, base: BaseImageInfo? = nil, project: String? = nil,
                       shapes: [Shape]? = nil, inkRegions: [Rect]? = nil, frames: [FrameInfo]? = nil,
                       intent: String? = nil, createdAt: Date = Date(), live: Bool = false) throws -> SnapshotManifest {
        let composite = try png(200, 100)
        var files = ["composite.png": composite]
        if base != nil { files["original.png"] = try png(400, 200) }
        let m = SnapshotManifest(createdAt: createdAt, note: "make the header taller", canvas: CanvasSize(width: 100, height: 50),
                                 exportRect: Rect(x: 0, y: 0, width: 100, height: 50), exportScale: 2, project: project,
                                 base: base, shapes: shapes, inkRegions: inkRegions, frames: frames, intent: intent,
                                 files: files.mapValues(sha256Hex))
        let dir = try tempDir()
        var urls: [String: URL] = [:]
        for (n, d) in files { let u = dir.appendingPathComponent(n); try d.write(to: u); urls[n] = u }
        try (live ? SnapshotStore.live(storage) : SnapshotStore(storage: storage)).commit(m, files: urls)
        return m
    }

    func setup(project: String? = nil) throws -> (ArrakisStorage, SketchTools) {
        let storage = ArrakisStorage(root: try Self.tempDir())
        try storage.prepare()
        return (storage, SketchTools(storage: storage, defaultProject: project))
    }

    @Test func listsToolsOverMCP() async throws {
        let (_, tools) = try setup()
        let (client, server) = try await Self.connect(tools)
        let names = try await client.listTools().tools.map(\.name)
        #expect(Set(names) == ["get_sketch", "send_to_ipad", "list_sketches", "wait_for_changes", "draw_on_canvas"])
        await client.disconnect(); await server.stop()
    }

    @Test func getSketchReturnsImageContentAndLogsRead() async throws {
        let (storage, tools) = try setup()
        let (client, server) = try await Self.connect(tools)
        let empty = try await client.callTool(name: "get_sketch", arguments: [:])
        #expect(empty.content.first?.textValue?.contains("No sketch yet") == true)
        let m = try Self.commit(storage)
        let r = try await client.callTool(name: "get_sketch", arguments: [:])
        #expect(r.isError != true)
        guard case .image(let data, let mime, _, _) = r.content.first else { Issue.record("no image"); return }
        #expect(mime == "image/png")
        #expect(try ImageTools.inspect(data).pixelWidth == 200)
        let text = r.content.compactMap(\.textValue).joined()
        #expect(text.contains("make the header taller"))
        #expect(text.contains(m.snapshotId))
        #expect(ReadLog(url: storage.readsLog).firstReads()[m.snapshotId.lowercased()] != nil)
        let again = try await client.callTool(name: "get_sketch", arguments: [:])
        #expect(again.content.compactMap(\.textValue).joined().contains("No new sketch since"))
        await client.disconnect(); await server.stop()
    }

    @Test func regionAndOriginalAreCroppedConsistently() throws {
        let (storage, tools) = try setup()
        let base = BaseImageInfo(sha256: String(repeating: "0", count: 64), pixelWidth: 400, pixelHeight: 200,
                                 transform: .scale(0.25), capture: CaptureInfo(url: "http://localhost:3000", viewport: [200, 100], dpr: 2))
        _ = try Self.commit(storage, base: base)
        let r = try tools.getSketch(GetSketchArgs(include_original: true, region: Rect(x: 10, y: 10, width: 20, height: 10)))
        let images = r.content.compactMap { c -> Data? in if case .image(let d, _, _, _) = c { return d }; return nil }
        #expect(images.count == 2)
        // composite: 2 px/pt → 40×20; original: 4 px/pt (inverse of 0.25) → 80×40.
        #expect(try ImageTools.inspect(images[0]).pixelWidth == 40)
        #expect(try ImageTools.inspect(images[1]).pixelWidth == 80)
        #expect(r.content.compactMap(\.textValue).joined().contains("may be stale"))
    }

    @Test func shapesFramesAndStoryboardAreDescribedExactly() throws {
        let (storage, tools) = try setup()
        let frames = [FrameInfo(title: "Closed", rect: Rect(x: 0, y: 0, width: 50, height: 50), order: 0, durationMs: 0),
                      FrameInfo(title: "Open", rect: Rect(x: 50, y: 0, width: 50, height: 50), order: 1, durationMs: 200, easing: "easeOut")]
        _ = try Self.commit(storage, shapes: [Shape(kind: .measure, from: [0, 0], to: [12, 0], value: 12, unit: "px")],
                            frames: frames, intent: "storyboard")
        let text = try tools.getSketch(GetSketchArgs()).content.compactMap(\.textValue).joined()
        #expect(text.contains("= 12px (user-specified, exact)"))
        #expect(text.contains("duration 200 ms, easing easeOut"))
        #expect(text.contains("successive states"))
        let one = try tools.getSketch(GetSketchArgs(frame_id: frames[1].id))
        guard case .image(let d, _, _, _) = one.content.first else { Issue.record("no image"); return }
        #expect(try ImageTools.inspect(d).pixelWidth == 100)
        #expect(throws: ToolError.self) { try tools.getSketch(GetSketchArgs(frame_id: "nope")) }
    }

    @Test func domAnchorsAppearForAnnotatedScreenshot() throws {
        let (storage, tools) = try setup()
        let base = BaseImageInfo(sha256: String(repeating: "0", count: 64), pixelWidth: 400, pixelHeight: 200, transform: .scale(0.25),
                                 capture: CaptureInfo(viewport: [200, 100], dpr: 2, scroll: [0, 0]),
                                 elements: [ElementBox(selector: "[data-testid=save]", label: "Save", testId: "save",
                                                       rect: Rect(x: 20, y: 20, width: 40, height: 20))])
        // CSS (18,18,44,24) → px ×2 → canvas ×0.25 = (9,9,22,12) canvas pt.
        _ = try Self.commit(storage, base: base, inkRegions: [Rect(x: 9, y: 9, width: 11, height: 6)])
        let text = try tools.getSketch(GetSketchArgs()).content.compactMap(\.textValue).joined()
        #expect(text.contains("[data-testid=save] \"Save\""))
    }

    @Test func sendToIPadQueuesAndValidates() throws {
        let (storage, tools) = try setup(project: "web")
        let dir = try Self.tempDir()
        let img = dir.appendingPathComponent("shot.png")
        try Self.png(64, 32).write(to: img)
        let cap = dir.appendingPathComponent("shot.capture.json")
        try Data(##"{"capture":{"url":"http://localhost:5173/","viewport":[1280,800],"dpr":2},"elements":[{"selector":"#a","rect":{"x":1,"y":2,"width":3,"height":4}}]}"##.utf8).write(to: cap)
        let r = try tools.sendToIPad(SendToIPadArgs(path: img.path, message: "circle the broken spacing", capture_path: cap.path))
        #expect(r.content.first?.textValue?.contains("Mac app is not running") == true)
        let pending = OutboxStore(storage: storage).pending()
        #expect(pending.count == 1)
        #expect(pending[0].project == "web")
        #expect(pending[0].capture?.dpr == 2)
        #expect(pending[0].elements?.first?.selector == "#a")
        #expect(throws: (any Error).self) { try tools.sendToIPad(SendToIPadArgs(path: "/etc/passwd")) }
        #expect(throws: (any Error).self) { try tools.sendToIPad(SendToIPadArgs(path: "relative.png")) }
    }

    @Test func liveCanvasIsReturnedWhenNewerThanLastDone() throws {
        let (storage, tools) = try setup()
        let done = try Self.commit(storage, createdAt: Date(timeIntervalSinceNow: -60))
        let live = try Self.commit(storage, createdAt: Date(timeIntervalSinceNow: -2), live: true)
        let text = try tools.getSketch(GetSketchArgs()).content.compactMap(\.textValue).joined()
        #expect(text.contains("LIVE canvas"))
        #expect(text.contains(try SnapshotStore.live(storage).directory(for: live.snapshotId).path))
        // Live reads leave no receipt (their IDs are transient).
        #expect(ReadLog(url: storage.readsLog).firstReads().isEmpty)
        #expect(try tools.listSketches(ListSketchesArgs()).content.compactMap(\.textValue).joined().contains("Live canvas"))

        // A newer Done wins over an older live frame, and is receipted.
        let newer = try Self.commit(storage, createdAt: Date())
        let text2 = try tools.getSketch(GetSketchArgs()).content.compactMap(\.textValue).joined()
        #expect(text2.contains(newer.snapshotId) && !text2.contains("LIVE"))
        #expect(ReadLog(url: storage.readsLog).firstReads()[newer.snapshotId.lowercased()] != nil)
        // Explicit IDs resolve in either store.
        #expect(try tools.getSketch(GetSketchArgs(snapshot_id: live.snapshotId)).content.compactMap(\.textValue).joined().contains("LIVE"))
        #expect(try tools.getSketch(GetSketchArgs(snapshot_id: done.snapshotId)).content.compactMap(\.textValue).joined().contains(done.snapshotId))
    }

    @Test func projectScopingNeverLeaksOtherProjects() throws {
        let (storage, _) = try setup()
        let a = try Self.commit(storage, project: "alpha", createdAt: Date(timeIntervalSince1970: 100))
        let b = try Self.commit(storage, project: "beta", createdAt: Date(timeIntervalSince1970: 200))
        let alpha = SketchTools(storage: storage, defaultProject: "alpha")
        #expect(try alpha.getSketch(GetSketchArgs()).content.compactMap(\.textValue).joined().contains(a.snapshotId))
        #expect(throws: ToolError.self) { try alpha.getSketch(GetSketchArgs(snapshot_id: b.snapshotId)) }
        let list = try alpha.listSketches(ListSketchesArgs()).content.compactMap(\.textValue).joined()
        #expect(list.contains(a.snapshotId) && !list.contains(b.snapshotId))
        // An explicit project argument cannot widen a --project-scoped server.
        #expect(throws: ToolError.self) { try alpha.getSketch(GetSketchArgs(project: "beta")) }
        #expect(throws: ToolError.self) { try alpha.listSketches(ListSketchesArgs(project: "beta")) }
    }
}
