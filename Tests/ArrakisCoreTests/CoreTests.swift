import Foundation
import Testing
@testable import ArrakisCore

@Suite struct GeometryTests {
    @Test func affineInverseRoundTrips() throws {
        let t = Affine(a: 0.4664, b: 0, c: 0, d: 0.4664, tx: 12, ty: -7)
        let inv = try #require(t.inverted())
        let p = t.apply(x: 300, y: 125)
        let back = inv.apply(x: p.x, y: p.y)
        #expect(abs(back.x - 300) < 1e-9 && abs(back.y - 125) < 1e-9)
    }

    @Test func singularAffineHasNoInverse() {
        #expect(Affine(a: 0, b: 0, c: 0, d: 0, tx: 1, ty: 1).inverted() == nil)
    }

    @Test func affineCodesAsSixNumbers() throws {
        let data = try JSONEncoder().encode(Affine.scale(2, tx: 3, ty: 4))
        #expect(String(decoding: data, as: UTF8.self) == "[2,0,0,2,3,4]")
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Affine.self, from: Data("[1,2]".utf8)) }
    }

    @Test func rectIntersection() {
        let a = Rect(x: 0, y: 0, width: 10, height: 10)
        #expect(a.intersection(Rect(x: 5, y: 5, width: 10, height: 10)) == Rect(x: 5, y: 5, width: 5, height: 5))
        #expect(a.intersection(Rect(x: 10, y: 0, width: 5, height: 5)) == nil)
    }

    @Test func compositeMappingUsesExportRectAndScale() {
        let m = TestSupport.manifest(files: [:])
        var mm = m
        mm.exportRect = Rect(x: 10, y: 20, width: 50, height: 50)
        mm.exportScale = 2
        let p = mm.canvasToComposite.apply(x: 10, y: 20)
        #expect(p.x == 0 && p.y == 0)
        #expect(mm.canvasToComposite.apply(x: 60, y: 70) == (x: 100, y: 100))
    }
}

@Suite struct SnapshotStoreTests {
    func setup() throws -> (ArrakisStorage, SnapshotStore, URL) {
        let root = try TestSupport.tempDir()
        let storage = ArrakisStorage(root: root)
        try storage.prepare()
        return (storage, SnapshotStore(storage: storage), root)
    }

    func write(_ files: [String: Data], in dir: URL) throws -> [String: URL] {
        var out: [String: URL] = [:]
        for (n, d) in files {
            let u = dir.appendingPathComponent(UUID().uuidString + n)
            try d.write(to: u)
            out[n] = u
        }
        return out
    }

    @Test func commitIsIdempotentAndListable() throws {
        let (_, store, root) = try setup()
        let files = ["composite.png": try TestSupport.png(width: 4, height: 4)]
        let m = TestSupport.manifest(files: files)
        let urls = try write(files, in: root)
        #expect(try store.commit(m, files: urls) == .created)
        #expect(try store.commit(m, files: urls) == .alreadyExists)
        #expect(store.list().map(\.snapshotId) == [m.snapshotId])
        #expect(try store.fileData(m.snapshotId, name: "composite.png") == files["composite.png"])
    }

    @Test func sameIdDifferentContentConflicts() throws {
        let (_, store, root) = try setup()
        let files = ["composite.png": try TestSupport.png(width: 4, height: 4)]
        let m = TestSupport.manifest(files: files)
        try store.commit(m, files: try write(files, in: root))
        var changed = m
        changed.note = "different"
        #expect(throws: ArrakisError.self) { try store.commit(changed, files: try write(files, in: root)) }
    }

    @Test func hashMismatchLeavesNoSnapshotBehind() throws {
        let (storage, store, root) = try setup()
        let files = ["composite.png": try TestSupport.png(width: 4, height: 4)]
        let m = TestSupport.manifest(files: files)
        let wrong = try write(["composite.png": try TestSupport.png(width: 5, height: 5)], in: root)
        #expect(throws: ArrakisError.self) { try store.commit(m, files: wrong) }
        #expect(store.list().isEmpty)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: storage.snapshots.path)
        #expect(leftovers.isEmpty)
    }

    @Test func rejectsBadIdsNamesAndProjects() throws {
        let (_, store, _) = try setup()
        var m = TestSupport.manifest(files: ["composite.png": Data([1])])
        m.snapshotId = "../../etc"
        #expect(throws: ArrakisError.self) { try store.validate(m) }
        var m2 = TestSupport.manifest(files: ["composite.png": Data([1]), "../x.png": Data([2])])
        #expect(throws: ArrakisError.self) { try store.validate(m2) }
        m2 = TestSupport.manifest(files: ["composite.png": Data([1])], project: "a/b")
        #expect(throws: ArrakisError.self) { try store.validate(m2) }
        #expect(throws: ArrakisError.self) { try store.load("not-a-uuid") }
    }

    @Test func listFiltersByProjectNewestFirst() throws {
        let (_, store, root) = try setup()
        let files = ["composite.png": try TestSupport.png(width: 2, height: 2)]
        let a = TestSupport.manifest(files: files, project: "alpha", createdAt: Date(timeIntervalSince1970: 100))
        let b = TestSupport.manifest(files: files, project: "beta", createdAt: Date(timeIntervalSince1970: 200))
        let u = TestSupport.manifest(files: files, project: nil, createdAt: Date(timeIntervalSince1970: 300))
        for m in [a, b, u] { try store.commit(m, files: try write(files, in: root)) }
        #expect(store.list().map(\.snapshotId) == [u.snapshotId, b.snapshotId, a.snapshotId])
        #expect(store.list(project: "alpha").map(\.snapshotId) == [u.snapshotId, a.snapshotId])
        #expect(store.list(project: "alpha", includeUntagged: false).map(\.snapshotId) == [a.snapshotId])
    }

    @Test func prepareRemovesCrashLeftovers() throws {
        let (storage, _, _) = try setup()
        let staging = storage.snapshots.appendingPathComponent(".staging-crash")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: staging.path)
        let fresh = storage.snapshots.appendingPathComponent(".staging-inflight")
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try storage.prepare()
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        // Another process may be mid-write: recent leftovers are kept.
        #expect(FileManager.default.fileExists(atPath: fresh.path))
    }
}

@Suite struct OutboxTests {
    func setup() throws -> (ArrakisStorage, OutboxStore, URL) {
        let root = try TestSupport.tempDir()
        let storage = ArrakisStorage(root: root)
        try storage.prepare()
        return (storage, OutboxStore(storage: storage), root)
    }

    @Test func enqueueAndMarkSent() throws {
        let (_, outbox, _) = try setup()
        let png = try TestSupport.png(width: 30, height: 20)
        let m = try outbox.enqueue(imageData: png, message: "hi", capture: CaptureInfo(dpr: 2), elements: nil, project: nil)
        #expect(m.pixelWidth == 30 && m.pixelHeight == 20 && m.mimeType == "image/png")
        #expect(outbox.pending().map(\.imageId) == [m.imageId])
        try outbox.markSent(m.imageId)
        try outbox.markSent(m.imageId)
        #expect(outbox.pending().isEmpty)
        #expect(try Data(contentsOf: outbox.imageURL(m)) == png)
    }

    @Test func rejectsNonImagesAndOversize() throws {
        let (_, outbox, _) = try setup()
        #expect(throws: ArrakisError.self) {
            try outbox.enqueue(imageData: Data("not an image".utf8), message: nil, capture: nil, elements: nil, project: nil)
        }
        #expect(throws: ArrakisError.self) {
            try outbox.enqueue(imageData: try TestSupport.png(width: 5000, height: 4000), message: nil, capture: nil,
                               elements: nil, project: nil)
        }
    }

    @Test func rejectsRelativePathsDirectoriesAndEscapingSymlinks() throws {
        let (_, outbox, root) = try setup()
        #expect(throws: ArrakisError.self) { try outbox.enqueue(fileAt: "relative.png", message: nil, capture: nil, elements: nil, project: nil) }
        #expect(throws: ArrakisError.self) { try outbox.enqueue(fileAt: root.path, message: nil, capture: nil, elements: nil, project: nil) }
        let secretDir = try TestSupport.tempDir()
        let target = secretDir.appendingPathComponent("secret.png")
        try TestSupport.png(width: 2, height: 2).write(to: target)
        let link = root.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: ArrakisError.self) { try outbox.enqueue(fileAt: link.path, message: nil, capture: nil, elements: nil, project: nil) }
        let local = root.appendingPathComponent("real.png")
        try TestSupport.png(width: 2, height: 2).write(to: local)
        _ = try outbox.enqueue(fileAt: local.path, message: nil, capture: nil, elements: nil, project: nil)
    }

    @Test func oversizedElementListIsTrimmedToFitOneControlFrame() throws {
        let (_, outbox, _) = try setup()
        let png = try TestSupport.png(width: 30, height: 20)
        let els = (0..<2000).map { i in
            ElementBox(selector: "main > section:nth-child(\(i)) > div.card-with-a-long-class-name > div.inner-wrapper-with-another-long-name > button", label: "Button \(i)",
                       role: "button", testId: "card-\(i)", rect: Rect(x: 0, y: Double(i) * 40, width: 100, height: 30))
        }
        let m = try outbox.enqueue(imageData: png, message: nil, capture: nil, elements: els, project: nil)
        #expect(try ArrakisJSON.encoder().encode(m).count <= OutboxStore.maxManifestBytes)
        let kept = try #require(m.elements)
        #expect(!kept.isEmpty && kept.count < els.count)
        #expect(Array(els.prefix(kept.count)) == kept)
    }

    @Test func pendingLimitIsEnforced() throws {
        let (_, outbox, _) = try setup()
        let png = try TestSupport.png(width: 2, height: 2)
        for _ in 0..<OutboxStore.maxPending {
            _ = try outbox.enqueue(imageData: png, message: nil, capture: nil, elements: nil, project: nil)
        }
        #expect(throws: ArrakisError.self) { try outbox.enqueue(imageData: png, message: nil, capture: nil, elements: nil, project: nil) }
    }
}

@Suite struct ChunkAssemblerTests {
    @Test func resumesAndVerifies() throws {
        let dir = try TestSupport.tempDir()
        let a = ChunkAssembler(dir: dir)
        let data = Data((0..<1000).map { UInt8($0 % 251) })
        let hash = sha256Hex(data)
        #expect(try a.append(hash: hash, offset: 0, bytes: data[0..<400], totalSize: 1000) == .partial(nextOffset: 400))
        #expect(try a.append(hash: hash, offset: 700, bytes: data[700..<1000], totalSize: 1000) == .outOfOrder(expected: 400))
        #expect(a.receivedBytes(hash) == 400)
        guard case .complete(let url) = try a.append(hash: hash, offset: 400, bytes: data[400..<1000], totalSize: 1000) else {
            Issue.record("expected complete"); return
        }
        #expect(try Data(contentsOf: url) == data)
    }

    @Test func mismatchDiscardsPartial() throws {
        let a = ChunkAssembler(dir: try TestSupport.tempDir())
        let hash = sha256Hex(Data([1, 2, 3]))
        #expect(throws: ArrakisError.self) { try a.append(hash: hash, offset: 0, bytes: Data([9, 9, 9]), totalSize: 3) }
        #expect(a.receivedBytes(hash) == 0)
    }

    @Test func rejectsOverrunAndBadHash() throws {
        let a = ChunkAssembler(dir: try TestSupport.tempDir())
        let hash = sha256Hex(Data([1]))
        #expect(throws: ArrakisError.self) { try a.append(hash: hash, offset: 0, bytes: Data([1, 2]), totalSize: 1) }
        #expect(throws: ArrakisError.self) { try a.append(hash: "../../x", offset: 0, bytes: Data([1]), totalSize: 1) }
    }
}

@Suite struct ImageToolsTests {
    @Test func inspectAndCrop() throws {
        let png = try TestSupport.png(width: 40, height: 30)
        let info = try ImageTools.inspect(png)
        #expect(info.pixelWidth == 40 && info.pixelHeight == 30)
        let cropped = try ImageTools.crop(png, to: Rect(x: 10, y: 5, width: 100, height: 10))
        let c = try ImageTools.inspect(cropped)
        #expect(c.pixelWidth == 30 && c.pixelHeight == 10)
        #expect(throws: ArrakisError.self) { try ImageTools.crop(png, to: Rect(x: 100, y: 100, width: 5, height: 5)) }
    }

    @Test func jpegMagicAccepted() throws {
        #expect(throws: ArrakisError.self) { try ImageTools.inspect(Data([0xFF, 0xD8, 0xFF, 0x00])) }
        let thumb = try ImageTools.thumbnail(try TestSupport.png(width: 100, height: 50), maxPixel: 20)
        #expect(try ImageTools.inspect(thumb).mimeType == "image/jpeg")
    }
}

@Suite struct ReadLogTests {
    @Test func keepsEarliestReadAndSkipsTornLines() throws {
        let dir = try TestSupport.tempDir()
        let log = ReadLog(url: dir.appendingPathComponent("reads.jsonl"))
        let id = UUID().uuidString
        try log.append(.init(snapshotId: id, readAt: Date(timeIntervalSince1970: 200)))
        try log.append(.init(snapshotId: id, readAt: Date(timeIntervalSince1970: 100)))
        let handle = try FileHandle(forWritingTo: log.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"snapsh".utf8))
        try handle.close()
        #expect(log.firstReads()[id.lowercased()] == Date(timeIntervalSince1970: 100))
    }
}

@Suite struct ElementMatcherTests {
    let elements = [
        ElementBox(selector: "main", rect: Rect(x: 0, y: 0, width: 1280, height: 2000)),
        ElementBox(selector: "[data-testid=save]", label: "Save", testId: "save", rect: Rect(x: 100, y: 900, width: 80, height: 32)),
        ElementBox(selector: "[data-testid=cancel]", label: "Cancel", testId: "cancel", rect: Rect(x: 200, y: 900, width: 80, height: 32)),
    ]

    func base(dpr: Double, scrollY: Double, canvasScale: Double) -> BaseImageInfo {
        BaseImageInfo(sha256: String(repeating: "0", count: 64), pixelWidth: Int(1280 * dpr), pixelHeight: Int(800 * dpr),
                      transform: .scale(canvasScale),
                      capture: CaptureInfo(viewport: [1280, 800], dpr: dpr, scroll: [0, scrollY]), elements: elements)
    }

    @Test(arguments: [1.0, 2.0])
    func circleAroundButtonPicksButton(dpr: Double) throws {
        // Viewport scrolled 600 px: Save button is at viewport y = 300 CSS px.
        let scale = 0.5
        let b = base(dpr: dpr, scrollY: 600, canvasScale: scale)
        // Region drawn around (95…185, 295…337) CSS → canvas = css * dpr * scale.
        let k = dpr * scale
        let region = Rect(x: 95 * k, y: 295 * k, width: 90 * k, height: 42 * k)
        let match = try #require(ElementMatcher.match(regions: [region], base: b).first)
        #expect(match.candidates.first?.testId == "save")
        #expect(!match.ambiguous)
        #expect(abs(match.region.y - 895) < 1e-6)
    }

    @Test func regionSpanningTwoButtonsIsAmbiguous() throws {
        let b = base(dpr: 1, scrollY: 600, canvasScale: 1)
        let region = Rect(x: 150, y: 295, width: 80, height: 42)
        let match = try #require(ElementMatcher.match(regions: [region], base: b).first)
        #expect(match.ambiguous)
    }

    @Test func fullPageIgnoresScroll() throws {
        var b = base(dpr: 1, scrollY: 600, canvasScale: 1)
        b.capture?.fullPage = true
        let match = try #require(ElementMatcher.match(regions: [Rect(x: 95, y: 895, width: 90, height: 42)], base: b).first)
        #expect(match.candidates.first?.testId == "save")
    }

    @Test func noDprMeansNoMapping() {
        var b = base(dpr: 1, scrollY: 0, canvasScale: 1)
        b.capture?.dpr = nil
        #expect(ElementMatcher.match(regions: [Rect(x: 0, y: 0, width: 10, height: 10)], base: b).isEmpty)
    }
}

@Suite struct NameValidationTests {
    @Test func payloadNames() {
        #expect(isAllowedPayloadName("composite.png"))
        #expect(isAllowedPayloadName("frame-2.png"))
        #expect(!isAllowedPayloadName("../composite.png"))
        #expect(!isAllowedPayloadName("Composite.png"))
        #expect(!isAllowedPayloadName("x.svg"))
        #expect(!isAllowedPayloadName("manifest.json"))
    }

    @Test func projects() {
        #expect(isValidProject("my-web"))
        #expect(!isValidProject(".."))
        #expect(!isValidProject("a/b"))
        #expect(!isValidProject(""))
    }
}

@Suite struct DateCodingTests {
    @Test(arguments: [0.0, 1_700_000_000.123_456_7, 1_700_000_000.999_6, -1.5, 1_766_000_000.007])
    func encodeDecodeEncodeIsStable(_ t: Double) throws {
        let s1 = ArrakisJSON.formatDate(Date(timeIntervalSince1970: t))
        let d = try #require(ArrakisJSON.parseDate(s1))
        #expect(ArrakisJSON.formatDate(d) == s1)
    }

    @Test func parsesPlainSecondsAndRejectsJunk() {
        #expect(ArrakisJSON.parseDate("2026-12-22T18:00:00Z") == Date(timeIntervalSince1970: 1797962400))
        #expect(ArrakisJSON.parseDate("2026-12-22T18:00:00.5Z").map(ArrakisJSON.formatDate) == "2026-12-22T18:00:00.500Z")
        #expect(ArrakisJSON.parseDate("yesterday") == nil)
        #expect(ArrakisJSON.parseDate("2026-12-22T18:00:00.abcZ") == nil)
    }
}
