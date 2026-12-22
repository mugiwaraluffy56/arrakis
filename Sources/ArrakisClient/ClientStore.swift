import Foundation
import ArrakisCore

/// Inbox item on the iPad: an image the agent sent, plus local delivery state.
public struct InboxItem: Codable, Sendable, Hashable, Identifiable {
    public var manifest: OutboxManifest
    public var receivedAt: Date?
    public var openedAt: Date?
    /// Canvas created when the user opened this image for annotation.
    public var canvasId: String?

    public var id: String { manifest.imageId }
    public var isDownloaded: Bool { receivedAt != nil }
}

/// Committed snapshot as seen from the iPad.
public struct HistoryItem: Codable, Sendable, Hashable, Identifiable {
    public enum Status: String, Codable, Sendable {
        /// Saved on iPad, waiting for the Mac.
        case pending
        /// Durable on the Mac.
        case onMac
        /// An agent called get_sketch for it.
        case seen
    }

    public var manifest: SnapshotManifest
    public var status: Status
    public var ackedAt: Date?
    public var readAt: Date?

    public var id: String { manifest.snapshotId }
}

/// iPad-side storage: pending snapshots, history and inbox (docs/canvas-and-storage.md).
public struct ClientStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    var pendingDir: URL { root.appendingPathComponent("pending", isDirectory: true) }
    var historyDir: URL { root.appendingPathComponent("history", isDirectory: true) }
    var inboxDir: URL { root.appendingPathComponent("inbox", isDirectory: true) }
    var partsDir: URL { root.appendingPathComponent("inbox-parts", isDirectory: true) }
    var agentDir: URL { root.appendingPathComponent("agent", isDirectory: true) }
    var assembler: ChunkAssembler { ChunkAssembler(dir: partsDir) }

    public func prepare() throws {
        for d in [pendingDir, historyDir, inboxDir, partsDir, agentDir] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            AtomicFile.cleanLeftovers(in: d)
        }
    }

    // MARK: Snapshots

    /// Freezes a snapshot locally. This is the durable point for "Saved on iPad".
    public func savePending(_ manifest: SnapshotManifest, files: [String: Data]) throws {
        guard isValidID(manifest.snapshotId) else { throw ArrakisError.invalidID(manifest.snapshotId) }
        guard Set(files.keys) == Set(manifest.files.keys) else { throw ArrakisError.conflict("files do not match manifest") }
        for (name, data) in files where sha256Hex(data) != manifest.files[name] {
            throw ArrakisError.hashMismatch(file: name, expected: manifest.files[name] ?? "", actual: sha256Hex(data))
        }
        let staging = try AtomicFile.makeStaging(in: pendingDir)
        do {
            for (name, data) in files {
                guard isAllowedPayloadName(name) else { throw ArrakisError.conflict("file name not allowed: \(name)") }
                try AtomicFile.write(data, to: staging.appendingPathComponent(name))
            }
            let item = HistoryItem(manifest: manifest, status: .pending)
            try AtomicFile.write(try ArrakisJSON.encoder().encode(item), to: staging.appendingPathComponent("item.json"))
            try AtomicFile.publishDirectory(staging, to: pendingDir.appendingPathComponent(manifest.snapshotId.lowercased()))
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    public func pending() -> [HistoryItem] { items(in: pendingDir).sorted { $0.manifest.createdAt < $1.manifest.createdAt } }

    public func history() -> [HistoryItem] {
        (items(in: pendingDir) + items(in: historyDir)).sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    private func items(in dir: URL) -> [HistoryItem] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.compactMap { name in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name).appendingPathComponent("item.json")) else { return nil }
            return try? ArrakisJSON.decoder().decode(HistoryItem.self, from: data)
        }
    }

    public func snapshotFileURL(_ id: String, name: String) throws -> URL {
        guard isValidID(id), isAllowedPayloadName(name) else { throw ArrakisError.invalidID(id) }
        for dir in [pendingDir, historyDir] {
            let u = dir.appendingPathComponent(id.lowercased()).appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        throw ArrakisError.notFound("\(name) of snapshot \(id)")
    }

    /// Moves a pending snapshot to history once the Mac ACKed it. Idempotent.
    public func markAcked(_ id: String, at date: Date) throws {
        guard isValidID(id) else { throw ArrakisError.invalidID(id) }
        let src = pendingDir.appendingPathComponent(id.lowercased())
        let dst = historyDir.appendingPathComponent(id.lowercased())
        let fm = FileManager.default
        guard fm.fileExists(atPath: src.path) else { return }
        var item = try ArrakisJSON.decoder().decode(HistoryItem.self, from: Data(contentsOf: src.appendingPathComponent("item.json")))
        item.status = item.readAt == nil ? .onMac : .seen
        item.ackedAt = date
        try AtomicFile.write(try ArrakisJSON.encoder().encode(item), to: src.appendingPathComponent("item.json"))
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: src) } else { try fm.moveItem(at: src, to: dst) }
    }

    public func markRead(_ id: String, at date: Date) throws {
        guard isValidID(id) else { throw ArrakisError.invalidID(id) }
        for dir in [historyDir, pendingDir] {
            let url = dir.appendingPathComponent(id.lowercased()).appendingPathComponent("item.json")
            guard let data = try? Data(contentsOf: url) else { continue }
            var item = try ArrakisJSON.decoder().decode(HistoryItem.self, from: data)
            if item.readAt != nil { return }
            item.readAt = date
            if item.status != .pending { item.status = .seen }
            try AtomicFile.write(try ArrakisJSON.encoder().encode(item), to: url)
            return
        }
    }

    /// Newest read receipt known locally, sent in `hello` so the host only replays newer ones.
    public func latestReadAt() -> Date? { history().compactMap(\.readAt).max() }

    // MARK: Inbox

    public func inbox() -> [InboxItem] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: inboxDir.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.compactMap { inboxItem($0) }
            .sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    public func inboxItem(_ id: String) -> InboxItem? {
        guard isValidID(id) else { return nil }
        let url = inboxDir.appendingPathComponent(id.lowercased()).appendingPathComponent("item.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? ArrakisJSON.decoder().decode(InboxItem.self, from: data)
    }

    public func saveInbox(_ item: InboxItem) throws {
        guard isValidID(item.id) else { throw ArrakisError.invalidID(item.id) }
        let dir = inboxDir.appendingPathComponent(item.id.lowercased())
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try AtomicFile.write(try ArrakisJSON.encoder().encode(item), to: dir.appendingPathComponent("item.json"))
    }

    public func inboxImageURL(_ item: InboxItem) throws -> URL {
        guard isValidID(item.id), isAllowedPayloadName(item.manifest.fileName) else { throw ArrakisError.invalidID(item.id) }
        return inboxDir.appendingPathComponent(item.id.lowercased()).appendingPathComponent(item.manifest.fileName)
    }

    /// Moves a verified downloaded file into the inbox item.
    public func completeDownload(_ id: String, from blob: URL, at date: Date) throws {
        guard var item = inboxItem(id) else { throw ArrakisError.notFound("inbox item \(id)") }
        let dst = try inboxImageURL(item)
        if FileManager.default.fileExists(atPath: dst.path) { try FileManager.default.removeItem(at: blob) } else {
            try FileManager.default.moveItem(at: blob, to: dst)
        }
        item.receivedAt = date
        try saveInbox(item)
    }

    // MARK: Agent layers

    /// Newest agent layer per canvas, keyed by canvasId. Unreadable files are skipped.
    public func agentLayers() -> [String: AgentLayer] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: agentDir.path)) ?? []
        var out: [String: AgentLayer] = [:]
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            if let data = try? Data(contentsOf: agentDir.appendingPathComponent(name)),
               let layer = try? ArrakisJSON.decoder().decode(AgentLayer.self, from: data) {
                out[layer.canvasId] = layer
            }
        }
        return out
    }

    public func saveAgentLayer(_ layer: AgentLayer) throws {
        try layer.validate()
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try AtomicFile.write(try ArrakisJSON.encoder().encode(layer),
                             to: agentDir.appendingPathComponent("\(layer.canvasId.lowercased()).json"))
    }

    // MARK: Export / clear (F06)

    public func clearHistory() throws {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: historyDir.path)) ?? [] {
            try fm.removeItem(at: historyDir.appendingPathComponent(name))
        }
    }

    public func clearInbox() throws {
        let fm = FileManager.default
        for dir in [inboxDir, partsDir] {
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                try fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    public func byteCount() -> Int {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in e {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }
}
