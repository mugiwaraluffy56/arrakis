import CryptoKit
import Foundation

public enum ArrakisError: Error, LocalizedError, Equatable, Sendable {
    case invalidID(String)
    case invalidProject(String)
    case hashMismatch(file: String, expected: String, actual: String)
    case conflict(String)
    case notFound(String)
    case invalidImage(String)
    case tooLarge(String)
    case limitReached(String)
    case io(String)
    case schema(String)

    public var errorDescription: String? {
        switch self {
        case .invalidID(let id): "Invalid identifier: \(id)"
        case .invalidProject(let p): "Invalid project tag '\(p)'. Use letters, digits, '-', '_' or '.', max 64 characters."
        case .hashMismatch(let f, let e, let a): "Hash mismatch for \(f): expected \(e), got \(a)"
        case .conflict(let m): "Conflict: \(m)"
        case .notFound(let m): "Not found: \(m)"
        case .invalidImage(let m): "Invalid image: \(m)"
        case .tooLarge(let m): "Too large: \(m)"
        case .limitReached(let m): "Limit reached: \(m)"
        case .io(let m): "I/O error: \(m)"
        case .schema(let m): "Unsupported schema: \(m)"
        }
    }
}

public func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

public func sha256Hex(fileAt url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
        hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

public enum AtomicFile {
    /// Writes `data` to `url` via temp file + fsync + rename so readers never see a partial file.
    public static func write(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".tmp-\(UUID().uuidString)-\(url.lastPathComponent)")
        do {
            guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else {
                throw ArrakisError.io("cannot create \(tmp.lastPathComponent) in \(dir.path)")
            }
            let handle = try FileHandle(forWritingTo: tmp)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            if rename(tmp.path, url.path) != 0 {
                throw ArrakisError.io("rename to \(url.lastPathComponent) failed: \(String(cString: strerror(errno)))")
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    /// Publishes a fully written staging directory at `destination` with one atomic rename.
    /// Fails if `destination` already exists.
    public static func publishDirectory(_ staging: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        if renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            let err = errno
            if err == EEXIST || err == ENOTEMPTY {
                throw ArrakisError.conflict("\(destination.lastPathComponent) already exists")
            }
            throw ArrakisError.io("publish \(destination.lastPathComponent) failed: \(String(cString: strerror(err)))")
        }
    }

    /// Creates a fresh hidden staging directory next to `parent` entries.
    public static func makeStaging(in parent: URL) throws -> URL {
        let url = parent.appendingPathComponent(".staging-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Removes leftover `.tmp-*` files and `.staging-*` directories from an interrupted write.
    /// Only entries older than `minAge` are removed, so a concurrent writer in another process
    /// (host and several MCP servers share the directory) never loses an in-progress write.
    public static func cleanLeftovers(in dir: URL, minAge: TimeInterval = 600, now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix(".tmp-") || name.hasPrefix(".staging-") {
            let url = dir.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? .distantPast
            guard now.timeIntervalSince(modified) >= minAge else { continue }
            try? fm.removeItem(at: url)
        }
    }
}

extension FileManager {
    func ensureDirectory(_ url: URL, permissions: Int? = nil) throws {
        try createDirectory(at: url, withIntermediateDirectories: true,
                            attributes: permissions.map { [.posixPermissions: $0] })
        if let permissions {
            try setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
    }
}
