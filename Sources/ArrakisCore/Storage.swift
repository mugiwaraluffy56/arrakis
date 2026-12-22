import Foundation

/// Mac storage directory shared by the host app and the MCP server (docs/architecture.md).
public struct ArrakisStorage: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// `$ARRAKIS_HOME` or `~/Library/Application Support/Arrakis`.
    public static func defaultRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["ARRAKIS_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Arrakis", isDirectory: true)
    }

    public var snapshots: URL { root.appendingPathComponent("snapshots", isDirectory: true) }
    public var outbox: URL { root.appendingPathComponent("outbox", isDirectory: true) }
    public var sent: URL { root.appendingPathComponent("sent", isDirectory: true) }
    public var incoming: URL { root.appendingPathComponent("incoming", isDirectory: true) }
    /// Latest in-progress canvas streamed from the iPad while the user draws (live mode).
    public var live: URL { root.appendingPathComponent("live", isDirectory: true) }
    /// Agent annotation layers, one per iPad canvas (`draw_on_canvas`).
    public var annotations: URL { root.appendingPathComponent("annotations", isDirectory: true) }
    public var readsLog: URL { root.appendingPathComponent("reads.jsonl") }
    public var statusFile: URL { root.appendingPathComponent("status.json") }
    public var projectsFile: URL { root.appendingPathComponent("projects.json") }

    /// Creates the directory tree with owner-only permissions and removes leftovers from crashes.
    public func prepare() throws {
        let fm = FileManager.default
        try fm.ensureDirectory(root, permissions: 0o700)
        for dir in [snapshots, outbox, sent, incoming, live, annotations] {
            try fm.ensureDirectory(dir)
            AtomicFile.cleanLeftovers(in: dir)
        }
        AtomicFile.cleanLeftovers(in: root)
    }
}

/// Allowed file names inside snapshot/outbox directories.
public func isAllowedPayloadName(_ name: String) -> Bool {
    let parts = name.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 2, ["png", "jpg"].contains(parts[1]), !parts[0].isEmpty, parts[0].count <= 40 else {
        return false
    }
    return parts[0].allSatisfy { ($0.isASCII && ($0.isLowercase || $0.isNumber)) || $0 == "-" }
}

public enum CommitOutcome: Equatable, Sendable {
    case created
    case alreadyExists
}

public struct SnapshotStore: Sendable {
    public let storage: ArrakisStorage
    /// Directory holding one subdirectory per snapshot: `snapshots/` (committed) or `live/` (in-progress canvas).
    public let base: URL
    public static let maxNoteLength = 10_000

    public init(storage: ArrakisStorage) { self.storage = storage; self.base = storage.snapshots }

    /// The live store: same layout, keeps only the newest few in-progress canvases.
    public static func live(_ storage: ArrakisStorage) -> SnapshotStore { SnapshotStore(storage: storage, base: storage.live) }

    private init(storage: ArrakisStorage, base: URL) { self.storage = storage; self.base = base }

    /// Deletes all but the `keep` newest entries. Keeping more than one lets a concurrent reader finish
    /// with the previous version while a new one is published.
    public func prune(keep: Int) {
        for m in list().dropFirst(keep) {
            if let dir = try? directory(for: m.snapshotId) { try? FileManager.default.removeItem(at: dir) }
        }
    }

    public func validate(_ m: SnapshotManifest) throws {
        guard m.schema <= manifestSchemaVersion else { throw ArrakisError.schema("snapshot schema \(m.schema)") }
        guard isValidID(m.snapshotId) else { throw ArrakisError.invalidID(m.snapshotId) }
        if let r = m.replyTo, !isValidID(r) { throw ArrakisError.invalidID(r) }
        if let p = m.project, !isValidProject(p) { throw ArrakisError.invalidProject(p) }
        guard m.files["composite.png"] != nil else { throw ArrakisError.conflict("manifest lacks composite.png") }
        for (name, hash) in m.files {
            guard isAllowedPayloadName(name) else { throw ArrakisError.conflict("file name not allowed: \(name)") }
            guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { throw ArrakisError.conflict("bad hash for \(name)") }
        }
        if (m.note?.count ?? 0) > Self.maxNoteLength {
            throw ArrakisError.tooLarge("note exceeds \(Self.maxNoteLength) characters")
        }
        guard m.exportScale > 0, m.exportRect.width > 0, m.exportRect.height > 0 else {
            throw ArrakisError.conflict("invalid export geometry")
        }
        if let c = m.canvasId, !isValidID(c) { throw ArrakisError.invalidID(c) }
        if (m.strokes?.count ?? 0) > Self.maxStrokes { throw ArrakisError.tooLarge("more than \(Self.maxStrokes) strokes") }
    }

    /// Stroke metadata cap per manifest (the iPad sends the newest ones); keeps offers under the control-frame limit.
    public static let maxStrokes = 600

    public func directory(for id: String) throws -> URL {
        guard isValidID(id) else { throw ArrakisError.invalidID(id) }
        return base.appendingPathComponent(id.lowercased(), isDirectory: true)
    }

    /// Commits a snapshot whose files are at `files` (name → local URL). Verifies every hash,
    /// then publishes the directory atomically. Same ID + identical manifest is idempotent.
    @discardableResult
    public func commit(_ manifest: SnapshotManifest, files: [String: URL]) throws -> CommitOutcome {
        try validate(manifest)
        let dest = try directory(for: manifest.snapshotId)
        if let existing = try? load(manifest.snapshotId) {
            return try sameManifest(existing, manifest) ? .alreadyExists : {
                throw ArrakisError.conflict("snapshot \(manifest.snapshotId) exists with different content")
            }()
        }
        guard Set(files.keys) == Set(manifest.files.keys) else {
            throw ArrakisError.conflict("file set does not match manifest")
        }
        let staging = try AtomicFile.makeStaging(in: base)
        do {
            for (name, src) in files {
                let actual = try sha256Hex(fileAt: src)
                guard actual == manifest.files[name] else {
                    throw ArrakisError.hashMismatch(file: name, expected: manifest.files[name]!, actual: actual)
                }
                try AtomicFile.write(try Data(contentsOf: src), to: staging.appendingPathComponent(name))
            }
            try AtomicFile.write(try ArrakisJSON.encoder().encode(manifest),
                                 to: staging.appendingPathComponent("manifest.json"))
            try AtomicFile.publishDirectory(staging, to: dest)
            return .created
        } catch ArrakisError.conflict(let msg) where msg.hasSuffix("already exists") {
            // Lost a race with another writer of the same snapshot.
            try? FileManager.default.removeItem(at: staging)
            let existing = try load(manifest.snapshotId)
            guard try sameManifest(existing, manifest) else {
                throw ArrakisError.conflict("snapshot \(manifest.snapshotId) exists with different content")
            }
            return .alreadyExists
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    private func sameManifest(_ a: SnapshotManifest, _ b: SnapshotManifest) throws -> Bool {
        let e = ArrakisJSON.encoder()
        return try e.encode(a) == e.encode(b)
    }

    public func exists(_ id: String) -> Bool {
        guard let dir = try? directory(for: id) else { return false }
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path)
    }

    public func load(_ id: String) throws -> SnapshotManifest {
        let url = try directory(for: id).appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url) else { throw ArrakisError.notFound("snapshot \(id)") }
        let m = try ArrakisJSON.decoder().decode(SnapshotManifest.self, from: data)
        guard m.schema <= manifestSchemaVersion else { throw ArrakisError.schema("snapshot schema \(m.schema)") }
        return m
    }

    public func fileData(_ id: String, name: String) throws -> Data {
        guard isAllowedPayloadName(name) else { throw ArrakisError.notFound(name) }
        let url = try directory(for: id).appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { throw ArrakisError.notFound("\(name) in snapshot \(id)") }
        return data
    }

    /// Newest first. Skips unreadable directories rather than failing the whole listing.
    public func list(project: String? = nil, includeUntagged: Bool = true) -> [SnapshotManifest] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }
            .compactMap { try? load($0) }
            .filter { m in
                guard let project else { return true }
                return m.project == project || (includeUntagged && m.project == nil)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }
}

public struct OutboxStore: Sendable {
    public let storage: ArrakisStorage
    public static let maxPending = 100
    public static let maxMessageLength = 4_000
    /// Leaves headroom under the 256 KiB control frame for the envelope.
    public static let maxManifestBytes = 200 * 1024

    public init(storage: ArrakisStorage) { self.storage = storage }

    /// Validates and queues image bytes for the iPad. Returns the manifest.
    public func enqueue(imageData: Data, message: String?, capture: CaptureInfo?, elements: [ElementBox]?,
                        project: String?, now: Date = Date()) throws -> OutboxManifest {
        if let p = project, !isValidProject(p) { throw ArrakisError.invalidProject(p) }
        if (message?.count ?? 0) > Self.maxMessageLength {
            throw ArrakisError.tooLarge("message exceeds \(Self.maxMessageLength) characters")
        }
        if (elements?.count ?? 0) > 2_000 { throw ArrakisError.tooLarge("more than 2000 element boxes") }
        guard pending().count < Self.maxPending else {
            throw ArrakisError.limitReached("\(Self.maxPending) images are already waiting for the iPad")
        }
        let info = try ImageTools.inspect(imageData)
        let hash = sha256Hex(imageData)
        var manifest = OutboxManifest(createdAt: now, message: message, sha256: hash, byteCount: imageData.count,
                                      mimeType: info.mimeType, fileName: "image.\(info.fileExtension)",
                                      pixelWidth: info.pixelWidth, pixelHeight: info.pixelHeight,
                                      capture: capture, elements: elements, project: project)
        // The manifest travels in one control frame (256 KiB). Keep the leading (top-of-document) element
        // boxes that fit rather than failing delivery.
        while try ArrakisJSON.encoder().encode(manifest).count > Self.maxManifestBytes {
            guard let els = manifest.elements, !els.isEmpty else {
                throw ArrakisError.tooLarge("image metadata exceeds \(Self.maxManifestBytes) bytes")
            }
            manifest.elements = els.count == 1 ? nil : Array(els.prefix(els.count / 2))
        }
        let staging = try AtomicFile.makeStaging(in: storage.outbox)
        do {
            try AtomicFile.write(imageData, to: staging.appendingPathComponent(manifest.fileName))
            try AtomicFile.write(try ArrakisJSON.encoder().encode(manifest),
                                 to: staging.appendingPathComponent("manifest.json"))
            try AtomicFile.publishDirectory(staging, to: storage.outbox.appendingPathComponent(manifest.imageId.lowercased()))
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        return manifest
    }

    /// Reads, validates and queues an image file. Rejects non-regular files and symlinks
    /// that resolve outside the directory they appear in.
    public func enqueue(fileAt path: String, message: String?, capture: CaptureInfo?, elements: [ElementBox]?,
                        project: String?) throws -> OutboxManifest {
        let data = try Self.readImageFile(at: path)
        return try enqueue(imageData: data, message: message, capture: capture, elements: elements, project: project)
    }

    public static func readImageFile(at path: String) throws -> Data {
        try readUserFile(at: path, maxBytes: ImageLimits.maxBytes)
    }

    /// Reads a caller-named file: absolute path, regular file, symlinks may not leave their directory, size-capped.
    public static func readUserFile(at path: String, maxBytes: Int) throws -> Data {
        guard path.hasPrefix("/") else { throw ArrakisError.invalidImage("path must be absolute: \(path)") }
        let url = URL(fileURLWithPath: path)
        let resolved = url.resolvingSymlinksInPath()
        if resolved.path != url.standardizedFileURL.path {
            let originalDir = url.deletingLastPathComponent().resolvingSymlinksInPath().path
            guard resolved.deletingLastPathComponent().path == originalDir else {
                throw ArrakisError.invalidImage("symlink leaves its directory: \(path)")
            }
        }
        let attrs: [FileAttributeKey: Any]
        do { attrs = try FileManager.default.attributesOfItem(atPath: resolved.path) } catch {
            throw ArrakisError.notFound(path)
        }
        guard attrs[.type] as? FileAttributeType == .typeRegular else {
            throw ArrakisError.invalidImage("not a regular file: \(path)")
        }
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard size <= maxBytes else {
            throw ArrakisError.tooLarge("file is \(size) bytes; limit is \(maxBytes)")
        }
        return try Data(contentsOf: resolved)
    }

    /// Oldest first.
    public func pending() -> [OutboxManifest] { list(storage.outbox) }
    public func sentItems() -> [OutboxManifest] { list(storage.sent) }

    private func list(_ dir: URL) -> [OutboxManifest] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.compactMap { name in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name).appendingPathComponent("manifest.json")) else {
                return nil
            }
            return try? ArrakisJSON.decoder().decode(OutboxManifest.self, from: data)
        }.sorted { $0.createdAt < $1.createdAt }
    }

    public func imageURL(_ m: OutboxManifest) throws -> URL {
        guard isValidID(m.imageId), isAllowedPayloadName(m.fileName) else { throw ArrakisError.invalidID(m.imageId) }
        for dir in [storage.outbox, storage.sent] {
            let url = dir.appendingPathComponent(m.imageId.lowercased()).appendingPathComponent(m.fileName)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        throw ArrakisError.notFound("image \(m.imageId)")
    }

    public func manifest(_ id: String) throws -> OutboxManifest {
        guard isValidID(id) else { throw ArrakisError.invalidID(id) }
        for dir in [storage.outbox, storage.sent] {
            let url = dir.appendingPathComponent(id.lowercased()).appendingPathComponent("manifest.json")
            if let data = try? Data(contentsOf: url) { return try ArrakisJSON.decoder().decode(OutboxManifest.self, from: data) }
        }
        throw ArrakisError.notFound("image \(id)")
    }

    /// Moves a delivered image from `outbox/` to `sent/`. Idempotent.
    public func markSent(_ id: String) throws {
        guard isValidID(id) else { throw ArrakisError.invalidID(id) }
        let src = storage.outbox.appendingPathComponent(id.lowercased())
        let dst = storage.sent.appendingPathComponent(id.lowercased())
        let fm = FileManager.default
        guard fm.fileExists(atPath: src.path) else {
            if fm.fileExists(atPath: dst.path) { return }
            throw ArrakisError.notFound("outbox image \(id)")
        }
        try fm.ensureDirectory(storage.sent)
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: src); return }
        try fm.moveItem(at: src, to: dst)
    }
}

/// Append-only log of agent reads, written by the MCP server and relayed to the iPad by the host.
public struct ReadLog: Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public var snapshotId: String
        public var readAt: Date
        public init(snapshotId: String, readAt: Date) { self.snapshotId = snapshotId; self.readAt = readAt }
    }

    public let url: URL
    public init(url: URL) { self.url = url }

    public func append(_ entry: Entry) throws {
        var line = try ArrakisJSON.encoder().encode(entry)
        line.append(0x0A)
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { throw ArrakisError.io("open reads log: \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        // Single write(2) with O_APPEND keeps concurrent appenders from interleaving short lines.
        let written = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written == line.count else { throw ArrakisError.io("short write to reads log") }
    }

    /// Earliest read time per snapshot. Ignores malformed lines (e.g. a torn final line).
    public func firstReads() -> [String: Date] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        var result: [String: Date] = [:]
        let decoder = ArrakisJSON.decoder()
        for line in data.split(separator: 0x0A) {
            guard let e = try? decoder.decode(Entry.self, from: Data(line)) else { continue }
            let key = e.snapshotId.lowercased()
            if let existing = result[key], existing <= e.readAt { continue }
            result[key] = e.readAt
        }
        return result
    }
}

/// Host liveness written by the Mac app and read by the MCP server.
public struct HostStatus: Codable, Sendable, Equatable {
    public var hostRunning: Bool
    public var ipadConnected: Bool
    public var deviceName: String?
    public var updatedAt: Date
    public var pid: Int32

    public init(hostRunning: Bool, ipadConnected: Bool, deviceName: String?, updatedAt: Date = Date(),
                pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
        self.hostRunning = hostRunning; self.ipadConnected = ipadConnected; self.deviceName = deviceName
        self.updatedAt = updatedAt; self.pid = pid
    }

    public static func read(_ storage: ArrakisStorage) -> HostStatus? {
        guard let data = try? Data(contentsOf: storage.statusFile),
              var s = try? ArrakisJSON.decoder().decode(HostStatus.self, from: data) else { return nil }
        // A crashed host leaves a stale file; trust it only if the process is alive.
        if s.hostRunning, kill(s.pid, 0) != 0, errno == ESRCH {
            s.hostRunning = false
            s.ipadConnected = false
        }
        return s
    }

    public func write(_ storage: ArrakisStorage) throws {
        try AtomicFile.write(try ArrakisJSON.encoder().encode(self), to: storage.statusFile)
    }
}

/// Projects announced by MCP servers launched with `--project` (F10).
public struct ProjectRegistry: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func all() -> [String] {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list.filter(isValidProject)
    }

    // shortcut: read-modify-write without a lock; two servers registering at the same instant can drop one name, which reappears on its next launch. Add flock if that matters.
    public func register(_ project: String) throws {
        guard isValidProject(project) else { throw ArrakisError.invalidProject(project) }
        var list = all()
        guard !list.contains(project) else { return }
        list.append(project)
        list.sort()
        try AtomicFile.write(try JSONEncoder().encode(list), to: url)
    }
}
