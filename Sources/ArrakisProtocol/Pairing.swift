import Foundation

/// Contents of the pairing QR code shown by the Mac (docs/transport.md).
public struct PairingPayload: Codable, Sendable, Equatable {
    public var v: Int
    public var hostId: String
    /// Base64 of the 32-byte pre-shared key.
    public var psk: String
    /// Bonjour service instance name.
    public var name: String
    /// Optional direct address for networks where Bonjour is blocked.
    public var host: String?
    public var port: UInt16?

    public init(hostId: String, psk: Data, name: String, host: String? = nil, port: UInt16? = nil) {
        self.v = wireVersion
        self.hostId = hostId; self.psk = psk.base64EncodedString(); self.name = name
        self.host = host; self.port = port
    }

    public var pskData: Data? {
        guard let d = Data(base64Encoded: psk), d.count == 32 else { return nil }
        return d
    }

    public static let scheme = "arrakis-pair:"

    /// Text encoded into the QR code / pasted manually.
    public func encodedString() throws -> String {
        let json = try JSONEncoder().encode(self)
        return Self.scheme + json.base64EncodedString()
    }

    public static func decode(_ text: String) throws -> PairingPayload {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(scheme), let json = Data(base64Encoded: String(trimmed.dropFirst(scheme.count))) else {
            throw ProtocolError.invalid("not an Arrakis pairing code")
        }
        let p: PairingPayload
        do { p = try JSONDecoder().decode(PairingPayload.self, from: json) } catch {
            throw ProtocolError.invalid("pairing code is damaged")
        }
        guard p.v == wireVersion else { throw ProtocolError.unsupportedVersion(p.v) }
        guard UUID(uuidString: p.hostId) != nil else { throw ProtocolError.invalid("pairing host id") }
        guard p.pskData != nil else { throw ProtocolError.invalid("pairing key") }
        return p
    }
}

public enum Bonjour {
    public static let serviceType = "_arrakis._tcp"
    public static let hostIdKey = "hostId"
    public static let versionKey = "v"
}
