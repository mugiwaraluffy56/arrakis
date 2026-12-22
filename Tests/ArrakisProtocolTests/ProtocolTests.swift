import Foundation
import Testing
import ArrakisCore
@testable import ArrakisProtocol

@Suite struct FramingTests {
    @Test func decodesSplitAndMergedFrames() throws {
        let a = Frame(kind: .control, payload: Data("hello".utf8)).encoded()
        let b = Frame(kind: .chunk, payload: Data(repeating: 7, count: 60)).encoded()
        let stream = a + b
        var decoder = FrameDecoder()
        var frames: [Frame] = []
        // Feed one byte at a time: every split point must work.
        for byte in stream { frames += try decoder.append(Data([byte])) }
        #expect(frames.count == 2)
        #expect(frames[0].payload == Data("hello".utf8))
        var merged = FrameDecoder()
        #expect(try merged.append(stream).count == 2)
    }

    @Test func rejectsOversizeBeforeBuffering() {
        var header = Data()
        withUnsafeBytes(of: UInt32(FrameLimits.maxControl + 2).bigEndian) { header.append(contentsOf: $0) }
        header.append(FrameKind.control.rawValue)
        var d = FrameDecoder()
        #expect(throws: FramingError.self) { try d.append(header) }
    }

    @Test func rejectsUnknownKindAndEmpty() {
        var d = FrameDecoder()
        #expect(throws: FramingError.unknownKind(9)) { try d.append(Data([0, 0, 0, 1, 9])) }
        var e = FrameDecoder()
        #expect(throws: FramingError.empty) { try e.append(Data([0, 0, 0, 0, 1])) }
    }

    @Test func chunkRoundTrip() throws {
        let data = Data((0..<1000).map { UInt8($0 % 256) })
        let c = Chunk(hash: sha256Hex(data), offset: 5000, total: 10_000, data: data)
        #expect(try Chunk(frame: c.frame()) == c)
    }

    @Test func chunkRejectsBadRange() throws {
        let c = Chunk(hash: String(repeating: "a", count: 64), offset: 10, total: 5, data: Data([1]))
        #expect(throws: ProtocolError.self) { try Chunk(frame: c.frame()) }
        // offset + count would overflow Int: must be rejected, not trap.
        let huge = Chunk(hash: String(repeating: "a", count: 64), offset: Int.max, total: Int.max, data: Data([1]))
        #expect(throws: ProtocolError.self) { try Chunk(frame: huge.frame()) }
    }
}

@Suite struct MessageTests {
    static let manifest = SnapshotManifest(createdAt: Date(timeIntervalSince1970: 1_700_000_000.25), canvas: CanvasSize(width: 10, height: 10),
                                           exportRect: Rect(x: 0, y: 0, width: 10, height: 10), exportScale: 2,
                                           files: ["composite.png": String(repeating: "b", count: 64)])
    static let image = OutboxManifest(createdAt: Date(timeIntervalSince1970: 1_700_000_000.5), message: "look", sha256: String(repeating: "c", count: 64), byteCount: 3,
                                      mimeType: "image/png", fileName: "image.png", pixelWidth: 1, pixelHeight: 1,
                                      capture: CaptureInfo(dpr: 2), elements: nil, project: "web")

    static let all: [Message] = [
        .hello(Hello(deviceName: "iPad", readsSince: Date(timeIntervalSince1970: 1_700_000_000))),
        .helloOK(HelloOK(hostName: "Mac", projects: ["web"])),
        .snapshotOffer(SnapshotOffer(manifest: manifest, files: [FileRef(name: "composite.png", sha256: String(repeating: "b", count: 64), size: 3)])),
        .snapshotNeed(SnapshotNeed(snapshotId: manifest.snapshotId, files: [NeedEntry(sha256: "x", offset: 4)])),
        .snapshotAck(SnapshotAck(snapshotId: manifest.snapshotId, receivedAt: Date(timeIntervalSince1970: 1_700_000_001))),
        .snapshotRead(SnapshotRead(snapshotId: manifest.snapshotId, readAt: Date(timeIntervalSince1970: 1_700_000_002))),
        .imageAvailable(ImageAvailable(manifest: image)),
        .imageFetch(ImageFetch(imageId: image.imageId, offset: 0)),
        .imageAck(ImageAck(imageId: image.imageId)),
        .ping, .pong,
        .error(ErrorMessage(code: "x", message: "y", retryable: true, correlationId: "z")),
    ]

    @Test(arguments: all)
    func roundTrips(_ m: Message) throws {
        let frame = try Wire.encode(m, id: "id-1")
        let (id, decoded) = try Wire.decode(frame)
        #expect(id == "id-1")
        // Dates survive at millisecond precision; fixtures use exactly representable fractions.
        #expect(decoded == m)
    }

    @Test func rejectsOtherVersionsAndTypes() {
        let v2 = Frame(kind: .control, payload: Data(#"{"v":2,"type":"ping","id":"a","payload":{}}"#.utf8))
        #expect(throws: ProtocolError.unsupportedVersion(2)) { try Wire.decode(v2) }
        let unknown = Frame(kind: .control, payload: Data(#"{"v":1,"type":"rm -rf","id":"a","payload":{}}"#.utf8))
        #expect(throws: ProtocolError.unknownType("rm -rf")) { try Wire.decode(unknown) }
        let garbage = Frame(kind: .control, payload: Data("{".utf8))
        #expect(throws: ProtocolError.self) { try Wire.decode(garbage) }
    }
}

@Suite struct PairingTests {
    @Test func roundTripAndValidation() throws {
        let key = Data((0..<32).map { UInt8($0) })
        let p = PairingPayload(hostId: UUID().uuidString, psk: key, name: "Mac", host: "192.168.1.2", port: 52790)
        let decoded = try PairingPayload.decode(try p.encodedString())
        #expect(decoded == p)
        #expect(decoded.pskData == key)
        #expect(throws: ProtocolError.self) { try PairingPayload.decode("https://evil.example") }
        let short = PairingPayload(hostId: UUID().uuidString, psk: Data([1, 2]), name: "Mac")
        #expect(throws: ProtocolError.self) { try PairingPayload.decode(try short.encodedString()) }
    }
}
