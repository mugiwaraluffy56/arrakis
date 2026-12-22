import Foundation

public let wireVersion = 1

public enum FrameKind: UInt8, Sendable {
    case control = 0x01
    case chunk = 0x02
}

public enum FrameLimits {
    public static let maxControl = 256 * 1024
    /// Chunk payload = 32-byte hash + 8-byte offset + 8-byte total + data.
    public static let chunkHeader = 48
    public static let maxChunkData = 256 * 1024
    public static let maxChunk = chunkHeader + maxChunkData
}

public struct Frame: Sendable, Equatable {
    public var kind: FrameKind
    public var payload: Data

    public init(kind: FrameKind, payload: Data) { self.kind = kind; self.payload = payload }

    /// 4-byte big-endian length of (kind + payload), then kind, then payload.
    public func encoded() -> Data {
        var out = Data(capacity: 5 + payload.count)
        let len = UInt32(1 + payload.count).bigEndian
        withUnsafeBytes(of: len) { out.append(contentsOf: $0) }
        out.append(kind.rawValue)
        out.append(payload)
        return out
    }
}

public enum FramingError: Error, Equatable, LocalizedError {
    case unknownKind(UInt8)
    case tooLarge(kind: UInt8, length: Int)
    case empty

    public var errorDescription: String? {
        switch self {
        case .unknownKind(let k): "Unknown frame kind \(k)"
        case .tooLarge(let k, let l): "Frame kind \(k) of \(l) bytes exceeds limit"
        case .empty: "Empty frame"
        }
    }
}

/// Incremental decoder that handles frames split across or merged within reads.
/// Validates length against the per-kind limit before buffering the body.
public struct FrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) throws -> [Frame] {
        buffer.append(data)
        var frames: [Frame] = []
        while buffer.count >= 5 {
            let start = buffer.startIndex
            let len = Int(buffer[start]) << 24 | Int(buffer[start + 1]) << 16
                | Int(buffer[start + 2]) << 8 | Int(buffer[start + 3])
            guard len >= 1 else { throw FramingError.empty }
            let rawKind = buffer[start + 4]
            guard let kind = FrameKind(rawValue: rawKind) else { throw FramingError.unknownKind(rawKind) }
            let limit = kind == .control ? FrameLimits.maxControl : FrameLimits.maxChunk
            guard len - 1 <= limit else { throw FramingError.tooLarge(kind: rawKind, length: len - 1) }
            guard buffer.count >= 4 + len else { break }
            let payload = buffer.subdata(in: (start + 5)..<(start + 4 + len))
            frames.append(Frame(kind: kind, payload: payload))
            buffer.removeSubrange(start..<(start + 4 + len))
        }
        // Re-base so indices stay small after many removals.
        if buffer.isEmpty { buffer = Data() }
        return frames
    }
}

/// Binary chunk of a content-addressed file.
public struct Chunk: Sendable, Equatable {
    public var hash: String
    public var offset: Int
    public var total: Int
    public var data: Data

    public init(hash: String, offset: Int, total: Int, data: Data) {
        self.hash = hash; self.offset = offset; self.total = total; self.data = data
    }

    public func frame() throws -> Frame {
        guard data.count <= FrameLimits.maxChunkData else {
            throw FramingError.tooLarge(kind: FrameKind.chunk.rawValue, length: data.count)
        }
        guard let raw = Self.hexToBytes(hash), raw.count == 32 else { throw ProtocolError.invalid("chunk hash") }
        var p = Data(raw)
        withUnsafeBytes(of: UInt64(offset).bigEndian) { p.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt64(total).bigEndian) { p.append(contentsOf: $0) }
        p.append(data)
        return Frame(kind: .chunk, payload: p)
    }

    public init(frame: Frame) throws {
        guard frame.kind == .chunk, frame.payload.count >= FrameLimits.chunkHeader else {
            throw ProtocolError.invalid("chunk frame")
        }
        let p = frame.payload, s = p.startIndex
        hash = p[s..<(s + 32)].map { String(format: "%02x", $0) }.joined()
        func u64(_ at: Int) -> Int {
            p[(s + at)..<(s + at + 8)].reduce(0) { $0 << 8 | Int($1) }
        }
        offset = u64(32)
        total = u64(40)
        data = p.subdata(in: (s + 48)..<p.endIndex)
        guard offset >= 0, total >= 0, offset <= total, data.count <= total - offset else { throw ProtocolError.invalid("chunk range") }
    }

    static func hexToBytes(_ hex: String) -> [UInt8]? {
        guard hex.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        var it = hex.makeIterator()
        while let a = it.next(), let b = it.next() {
            guard let v = UInt8(String([a, b]), radix: 16) else { return nil }
            out.append(v)
        }
        return out
    }
}
