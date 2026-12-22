import Foundation
import ArrakisCore

public enum ProtocolError: Error, Equatable, LocalizedError {
    case invalid(String)
    case unsupportedVersion(Int)
    case unknownType(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let m): "Invalid message: \(m)"
        case .unsupportedVersion(let v): "Unsupported protocol version \(v); update both apps"
        case .unknownType(let t): "Unknown message type \(t)"
        }
    }
}

public struct FileRef: Codable, Sendable, Hashable {
    public var name: String
    public var sha256: String
    public var size: Int
    public init(name: String, sha256: String, size: Int) { self.name = name; self.sha256 = sha256; self.size = size }
}

public struct Hello: Codable, Sendable, Equatable {
    public var protocolVersion: Int
    public var deviceName: String
    /// Latest read receipt time the iPad already knows, so the host only replays newer ones.
    public var readsSince: Date?
    public init(protocolVersion: Int = wireVersion, deviceName: String, readsSince: Date?) {
        self.protocolVersion = protocolVersion; self.deviceName = deviceName; self.readsSince = readsSince
    }
}

public struct HelloOK: Codable, Sendable, Equatable {
    public var protocolVersion: Int
    public var hostName: String
    public var projects: [String]
    public init(protocolVersion: Int = wireVersion, hostName: String, projects: [String]) {
        self.protocolVersion = protocolVersion; self.hostName = hostName; self.projects = projects
    }
}

public struct SnapshotOffer: Codable, Sendable, Equatable {
    public var manifest: SnapshotManifest
    public var files: [FileRef]
    /// True for a live (in-progress) canvas update: newest wins, not durable on the iPad, stored in `live/`.
    public var live: Bool?
    public init(manifest: SnapshotManifest, files: [FileRef], live: Bool? = nil) {
        self.manifest = manifest; self.files = files; self.live = live
    }
}

public struct NeedEntry: Codable, Sendable, Equatable {
    public var sha256: String
    public var offset: Int
    public init(sha256: String, offset: Int) { self.sha256 = sha256; self.offset = offset }
}

public struct SnapshotNeed: Codable, Sendable, Equatable {
    public var snapshotId: String
    public var files: [NeedEntry]
    public init(snapshotId: String, files: [NeedEntry]) { self.snapshotId = snapshotId; self.files = files }
}

public struct SnapshotAck: Codable, Sendable, Equatable {
    public var snapshotId: String
    public var receivedAt: Date
    public init(snapshotId: String, receivedAt: Date) { self.snapshotId = snapshotId; self.receivedAt = receivedAt }
}

public struct SnapshotRead: Codable, Sendable, Equatable {
    public var snapshotId: String
    public var readAt: Date
    public init(snapshotId: String, readAt: Date) { self.snapshotId = snapshotId; self.readAt = readAt }
}

public struct ImageAvailable: Codable, Sendable, Equatable {
    public var manifest: OutboxManifest
    public init(manifest: OutboxManifest) { self.manifest = manifest }
}

public struct ImageFetch: Codable, Sendable, Equatable {
    public var imageId: String
    public var offset: Int
    public init(imageId: String, offset: Int) { self.imageId = imageId; self.offset = offset }
}

public struct ImageAck: Codable, Sendable, Equatable {
    public var imageId: String
    public init(imageId: String) { self.imageId = imageId }
}

public struct ErrorMessage: Codable, Sendable, Equatable {
    public var code: String
    public var message: String
    public var retryable: Bool
    public var correlationId: String?
    public init(code: String, message: String, retryable: Bool, correlationId: String? = nil) {
        self.code = code; self.message = message; self.retryable = retryable; self.correlationId = correlationId
    }
}

public enum Message: Sendable, Equatable {
    case hello(Hello)
    case helloOK(HelloOK)
    case snapshotOffer(SnapshotOffer)
    case snapshotNeed(SnapshotNeed)
    case snapshotAck(SnapshotAck)
    case snapshotRead(SnapshotRead)
    case imageAvailable(ImageAvailable)
    case imageFetch(ImageFetch)
    case imageAck(ImageAck)
    /// Host → iPad: the agent's annotations for one canvas (replaces the previous layer for that canvas).
    case agentLayer(AgentLayer)
    case ping
    case pong
    case error(ErrorMessage)

    public var type: String {
        switch self {
        case .hello: "hello"
        case .helloOK: "hello.ok"
        case .snapshotOffer: "snapshot.offer"
        case .snapshotNeed: "snapshot.need"
        case .snapshotAck: "snapshot.ack"
        case .snapshotRead: "snapshot.read"
        case .imageAvailable: "image.available"
        case .imageFetch: "image.fetch"
        case .imageAck: "image.ack"
        case .agentLayer: "agent.layer"
        case .ping: "ping"
        case .pong: "pong"
        case .error: "error"
        }
    }
}

private struct Empty: Codable {}

private struct EnvelopeHeader: Decodable {
    var v: Int
    var type: String
    var id: String
}

private struct Envelope<P: Encodable>: Encodable {
    var v: Int
    var type: String
    var id: String
    var payload: P
}

private struct PayloadOnly<P: Decodable>: Decodable {
    var payload: P
}

public enum Wire {
    public static func encode(_ message: Message, id: String = UUID().uuidString) throws -> Frame {
        let e = ArrakisJSON.encoder()
        func enc<P: Encodable>(_ p: P) throws -> Data {
            try e.encode(Envelope(v: wireVersion, type: message.type, id: id, payload: p))
        }
        let data: Data = switch message {
        case .hello(let p): try enc(p)
        case .helloOK(let p): try enc(p)
        case .snapshotOffer(let p): try enc(p)
        case .snapshotNeed(let p): try enc(p)
        case .snapshotAck(let p): try enc(p)
        case .snapshotRead(let p): try enc(p)
        case .imageAvailable(let p): try enc(p)
        case .imageFetch(let p): try enc(p)
        case .imageAck(let p): try enc(p)
        case .agentLayer(let p): try enc(p)
        case .ping, .pong: try enc(Empty())
        case .error(let p): try enc(p)
        }
        guard data.count <= FrameLimits.maxControl else {
            throw FramingError.tooLarge(kind: FrameKind.control.rawValue, length: data.count)
        }
        return Frame(kind: .control, payload: data)
    }

    public static func decode(_ frame: Frame) throws -> (id: String, message: Message) {
        guard frame.kind == .control else { throw ProtocolError.invalid("expected control frame") }
        let d = ArrakisJSON.decoder()
        let header: EnvelopeHeader
        do { header = try d.decode(EnvelopeHeader.self, from: frame.payload) } catch {
            throw ProtocolError.invalid("envelope: \(error)")
        }
        guard header.v == wireVersion else { throw ProtocolError.unsupportedVersion(header.v) }
        func dec<P: Decodable>(_: P.Type) throws -> P {
            do { return try d.decode(PayloadOnly<P>.self, from: frame.payload).payload } catch {
                throw ProtocolError.invalid("\(header.type) payload: \(error)")
            }
        }
        let m: Message = switch header.type {
        case "hello": .hello(try dec(Hello.self))
        case "hello.ok": .helloOK(try dec(HelloOK.self))
        case "snapshot.offer": .snapshotOffer(try dec(SnapshotOffer.self))
        case "snapshot.need": .snapshotNeed(try dec(SnapshotNeed.self))
        case "snapshot.ack": .snapshotAck(try dec(SnapshotAck.self))
        case "snapshot.read": .snapshotRead(try dec(SnapshotRead.self))
        case "image.available": .imageAvailable(try dec(ImageAvailable.self))
        case "image.fetch": .imageFetch(try dec(ImageFetch.self))
        case "image.ack": .imageAck(try dec(ImageAck.self))
        case "agent.layer": .agentLayer(try dec(AgentLayer.self))
        case "ping": .ping
        case "pong": .pong
        case "error": .error(try dec(ErrorMessage.self))
        default: throw ProtocolError.unknownType(header.type)
        }
        return (header.id, m)
    }
}


