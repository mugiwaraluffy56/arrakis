import ArrakisCore
import Foundation
import MCP
import Testing
@testable import ArrakisMCP

@Suite struct SketchViewTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    static func stroke(_ x: Double, _ y: Double, at s: Double) -> StrokeInfo {
        StrokeInfo(id: UUID().uuidString, bounds: Rect(x: x, y: y, width: 40, height: 20), createdAt: t0.addingTimeInterval(s), tool: "pen")
    }

    /// 1000×500 pt canvas at 2 px/pt (2000×1000 px composite) with marks at opposite corners.
    static func commitSparse(_ storage: ArrakisStorage, strokes: [StrokeInfo], viewport: Rect? = nil,
                             canvasId: String, createdAt: Date = Date(), live: Bool = true) throws -> SnapshotManifest {
        let composite = try MCPToolTests.png(2000, 1000)
        let m = SnapshotManifest(createdAt: createdAt, canvas: CanvasSize(width: 1000, height: 500),
                                 exportRect: Rect(x: 0, y: 0, width: 1000, height: 500), exportScale: 2,
                                 files: ["composite.png": sha256Hex(composite)], canvasId: canvasId, viewport: viewport,
                                 strokes: strokes)
        let dir = try MCPToolTests.tempDir()
        let u = dir.appendingPathComponent("composite.png")
        try composite.write(to: u)
        try (live ? SnapshotStore.live(storage) : SnapshotStore(storage: storage)).commit(m, files: ["composite.png": u])
        return m
    }

    func setup() throws -> (ArrakisStorage, SketchTools) {
        let storage = ArrakisStorage(root: try MCPToolTests.tempDir())
        try storage.prepare()
        return (storage, SketchTools(storage: storage, defaultProject: nil))
    }

    static func images(_ r: CallTool.Result) throws -> [ImageInfo] {
        try r.content.compactMap { c -> Data? in if case .image(let d, _, _, _) = c { return d }; return nil }.map(ImageTools.inspect)
    }

    @Test func groupsStrokesByTimeAndPlace() {
        let s = [Self.stroke(0, 0, at: 0), Self.stroke(30, 10, at: 1), // together
                 Self.stroke(900, 400, at: 1.5),                       // far away: new mark
                 Self.stroke(0, 0, at: 10)]                            // long pause: new mark
        let marks = Marks.group(s, newSince: Self.t0.addingTimeInterval(5))
        #expect(marks.map(\.strokeCount) == [2, 1, 1])
        #expect(marks.map(\.number) == [1, 2, 3])
        #expect(marks.map(\.isNew) == [false, false, true])
        #expect(Marks.clusters([Rect(x: 0, y: 0, width: 10, height: 10), Rect(x: 50, y: 0, width: 10, height: 10),
                                Rect(x: 900, y: 0, width: 10, height: 10)], gap: 100).count == 2)
    }

    @Test func renderDownsamplesToMaxDimension() throws {
        let img = try ImageTools.decodeOriented(try MCPToolTests.png(3000, 1500))
        let out = try SketchView.render(img, crop: Rect(x: 0, y: 0, width: 3000, height: 1500), maxDimension: 1500,
                                        badges: [.init(number: 1, rect: Rect(x: 10, y: 10, width: 50, height: 50), isNew: true)])
        #expect(out.pixelWidth == 1500 && out.pixelHeight == 750 && out.scale == 0.5)
        let small = try SketchView.render(img, crop: Rect(x: 100, y: 100, width: 200, height: 100), badges: [])
        #expect(small.pixelWidth == 200 && small.scale == 1)
    }

    @Test func autoSplitsSparseCanvasIntoOverviewAndTightCrops() throws {
        let (storage, tools) = try setup()
        _ = try Self.commitSparse(storage, strokes: [Self.stroke(20, 20, at: 0), Self.stroke(900, 440, at: 5)], canvasId: UUID().uuidString)
        let r = try tools.getSketch(GetSketchArgs())
        let imgs = try Self.images(r)
        #expect(imgs.count == 3) // overview + 2 areas
        #expect(imgs[0].pixelWidth == 1024)
        // Each area is the mark plus 48 pt padding at 2 px/pt, nowhere near the 2000 px composite.
        #expect(imgs[1].pixelWidth < 300 && imgs[2].pixelWidth < 300)
        let text = r.content.compactMap(\.textValue).joined()
        #expect(text.contains("Marks in drawing order") && text.contains("- 2:"))
        #expect(text.contains("DOWNSAMPLED")) // the overview says so
    }

    @Test func changesViewShowsOnlyNewMarksAfterFirstLook() throws {
        let (storage, tools) = try setup()
        let canvas = UUID().uuidString
        _ = try Self.commitSparse(storage, strokes: [Self.stroke(20, 20, at: 0)], canvasId: canvas, createdAt: Date(timeIntervalSinceNow: -5))
        let first = try tools.getSketch(GetSketchArgs(view: "changes"))
        #expect(first.content.compactMap(\.textValue).joined().contains("First look"))
        _ = try Self.commitSparse(storage, strokes: [Self.stroke(20, 20, at: 0), Self.stroke(900, 440, at: 30)], canvasId: canvas)
        let second = try tools.getSketch(GetSketchArgs(view: "changes"))
        let imgs = try Self.images(second)
        #expect(imgs.count == 1 && imgs[0].pixelWidth < 600)
        let text = second.content.compactMap(\.textValue).joined()
        #expect(text.contains("2 NEW") && text.contains("1 NEW since your last look"))
        let third = try tools.getSketch(GetSketchArgs(view: "changes"))
        #expect(try Self.images(third).isEmpty)
        #expect(third.content.compactMap(\.textValue).joined().contains("No new strokes"))
    }

    @Test func viewportViewCropsToWhatTheUserSees() throws {
        let (storage, tools) = try setup()
        _ = try Self.commitSparse(storage, strokes: [Self.stroke(20, 20, at: 0)], viewport: Rect(x: 500, y: 0, width: 400, height: 300),
                                  canvasId: UUID().uuidString)
        let imgs = try Self.images(try tools.getSketch(GetSketchArgs(view: "viewport")))
        #expect(imgs.count == 1 && imgs[0].pixelWidth == 800 && imgs[0].pixelHeight == 600)
        #expect(throws: ToolError.self) { try tools.getSketch(GetSketchArgs(view: "everything")) }
    }

    @Test func waitForChangesReturnsWhenTheUserPressesDone() async throws {
        let (storage, tools) = try setup()
        let canvas = UUID().uuidString
        _ = try Self.commitSparse(storage, strokes: [Self.stroke(20, 20, at: 0)], canvasId: canvas, createdAt: Date(timeIntervalSinceNow: -5))
        let quiet = try await tools.waitForChanges(WaitForChangesArgs(timeout_s: 1))
        #expect(quiet.content.compactMap(\.textValue).joined().contains("No changes"))
        Task {
            try await Task.sleep(for: .milliseconds(600))
            _ = try Self.commitSparse(storage, strokes: [Self.stroke(20, 20, at: 0), Self.stroke(500, 200, at: 9)],
                                      canvasId: canvas, live: false)
        }
        let started = Date()
        let r = try await tools.waitForChanges(WaitForChangesArgs(timeout_s: 20))
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(!(try Self.images(r)).isEmpty)
    }

    @Test func readsStillWorkWhenStorageIsReadOnly() throws {
        let (storage, tools) = try setup()
        _ = try MCPToolTests.commit(storage)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: storage.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storage.root.path) }
        let r = try tools.getSketch(GetSketchArgs())
        #expect(try Self.images(r).count == 1)
        #expect(r.content.compactMap(\.textValue).joined().contains("Read receipt not recorded"))
    }
}
