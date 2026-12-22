import Foundation

/// Reassembles content-addressed files from offset-tagged chunks, resumable across reconnects.
/// Partial data lives in `<dir>/<sha256>.part`; a verified file is promoted to `<dir>/<sha256>`.
public struct ChunkAssembler: Sendable {
    public let dir: URL

    public init(dir: URL) { self.dir = dir }

    private func partURL(_ hash: String) throws -> URL {
        guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { throw ArrakisError.invalidID(hash) }
        return dir.appendingPathComponent("\(hash.lowercased()).part")
    }

    public func completeURL(_ hash: String) throws -> URL {
        guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { throw ArrakisError.invalidID(hash) }
        return dir.appendingPathComponent(hash.lowercased())
    }

    public func isComplete(_ hash: String) -> Bool {
        guard let url = try? completeURL(hash) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Bytes already received for `hash` (full size if complete).
    public func receivedBytes(_ hash: String) -> Int {
        guard let part = try? partURL(hash), let done = try? completeURL(hash) else { return 0 }
        for url in [done, part] {
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber {
                return size.intValue
            }
        }
        return 0
    }

    public enum AppendResult: Equatable, Sendable {
        /// More bytes needed; next expected offset.
        case partial(nextOffset: Int)
        /// File verified and promoted.
        case complete(URL)
        /// Offset didn't match what we have; sender should resume from `expected`.
        case outOfOrder(expected: Int)
    }

    /// Appends `bytes` at `offset`. When the file reaches `totalSize`, verifies SHA-256 and promotes it.
    /// A hash mismatch discards the partial file and throws, so the sender restarts at 0.
    public func append(hash: String, offset: Int, bytes: Data, totalSize: Int) throws -> AppendResult {
        guard totalSize >= 0, totalSize <= ImageLimits.maxBytes else {
            throw ArrakisError.tooLarge("file of \(totalSize) bytes")
        }
        if isComplete(hash) { return .complete(try completeURL(hash)) }
        try FileManager.default.ensureDirectory(dir)
        let part = try partURL(hash)
        let have = receivedBytes(hash)
        guard offset == have else { return .outOfOrder(expected: have) }
        guard have + bytes.count <= totalSize else {
            try? FileManager.default.removeItem(at: part)
            throw ArrakisError.tooLarge("chunk overruns declared size")
        }
        if !FileManager.default.fileExists(atPath: part.path) {
            guard FileManager.default.createFile(atPath: part.path, contents: nil) else {
                throw ArrakisError.io("cannot create partial file")
            }
        }
        let handle = try FileHandle(forWritingTo: part)
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: bytes)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw ArrakisError.io("append failed: \(error.localizedDescription)")
        }
        let now = have + bytes.count
        guard now == totalSize else { return .partial(nextOffset: now) }
        let actual = try sha256Hex(fileAt: part)
        guard actual == hash.lowercased() else {
            try? FileManager.default.removeItem(at: part)
            throw ArrakisError.hashMismatch(file: hash, expected: hash, actual: actual)
        }
        let done = try completeURL(hash)
        if rename(part.path, done.path) != 0 {
            throw ArrakisError.io("promote failed: \(String(cString: strerror(errno)))")
        }
        return .complete(done)
    }

    /// Stores an already-complete file (e.g. a zero-length or locally produced blob) after verifying it.
    public func storeComplete(_ data: Data, hash: String) throws -> URL {
        guard sha256Hex(data) == hash.lowercased() else {
            throw ArrakisError.hashMismatch(file: hash, expected: hash, actual: sha256Hex(data))
        }
        let url = try completeURL(hash)
        if !FileManager.default.fileExists(atPath: url.path) { try AtomicFile.write(data, to: url) }
        return url
    }

    public func remove(_ hash: String) {
        if let u = try? completeURL(hash) { try? FileManager.default.removeItem(at: u) }
        if let u = try? partURL(hash) { try? FileManager.default.removeItem(at: u) }
    }
}
