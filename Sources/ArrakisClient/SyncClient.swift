import Foundation
import Network
import ArrakisCore
import ArrakisProtocol
import ArrakisTransport

public struct ClientState: Sendable, Equatable {
    public enum Connection: Sendable, Equatable {
        case unpaired
        case offline(String?)
        case connecting
        case connected(hostName: String)
    }

    public var connection: Connection = .unpaired
    public var history: [HistoryItem] = []
    public var inbox: [InboxItem] = []
    /// The agent's annotations per canvasId (an empty layer means the user or agent cleared it).
    public var agentLayers: [String: AgentLayer] = [:]
    public var projects: [String] = []
    public var uploading: String?
    /// When the Mac last confirmed the live canvas (nil until the first live update lands this session).
    public var liveSyncedAt: Date?
    public var lastError: String?

    public init() {}

    public var pendingCount: Int { history.filter { $0.status == .pending }.count }
    public var unreadCount: Int { inbox.filter { $0.openedAt == nil }.count }
}

/// iPad side of the link. Uploads committed snapshots, downloads agent images, records read receipts.
/// Runs only while the app is in the foreground (`start`/`stop` from scene phase).
public actor SyncClient {
    public nonisolated let store: ClientStore
    private let deviceName: String
    private var pairing: PairingPayload?
    private var running = false
    private var loopTask: Task<Void, Never>?
    private var conn: FramedConnection?
    private var state = ClientState()
    private var wake: CheckedContinuation<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    /// Snapshots the Mac rejected permanently (conflict, invalid); kept pending and never resent automatically.
    private var conflicted: Set<String> = []
    /// Snapshots that failed with a retryable error; skipped until the next session so one bad item can't block the queue.
    private var deferred: Set<String> = []
    /// Images with a fetch in flight this session, so duplicate announces don't trigger duplicate transfers.
    private var fetching: Set<String> = []

    /// Live canvas: newest render waiting to go, and the one the Mac is currently receiving. Memory only;
    /// a lost update is simply superseded by the next one.
    private struct LiveUpdate { var manifest: SnapshotManifest; var files: [String: Data] }
    private var liveLatest: LiveUpdate?
    private var liveInFlight: LiveUpdate?

    public nonisolated let states: AsyncStream<ClientState>
    private let stateContinuation: AsyncStream<ClientState>.Continuation

    public init(store: ClientStore, deviceName: String) {
        self.store = store
        self.deviceName = deviceName
        var c: AsyncStream<ClientState>.Continuation!
        states = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { c = $0 }
        stateContinuation = c
    }

    public func setup() throws {
        try store.prepare()
        refresh()
    }

    public func currentState() -> ClientState { state }

    public func setPairing(_ p: PairingPayload?) {
        pairing = p
        conn?.cancel()
        state.connection = p == nil ? .unpaired : .offline(nil)
        publish()
        kick()
    }

    // MARK: Lifecycle

    public func start() {
        guard !running else { kick(); return }
        running = true
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            if path.status == .satisfied { Task { await self?.kick() } }
        }
        monitor.start(queue: DispatchQueue(label: "arrakis.path"))
        pathMonitor = monitor
        loopTask = Task { [weak self] in await self?.runLoop() }
    }

    public func stop() {
        running = false
        pathMonitor?.cancel()
        pathMonitor = nil
        loopTask?.cancel()
        loopTask = nil
        conn?.cancel()
        conn = nil
        kick()
        if pairing != nil { state.connection = .offline(nil) }
        publish()
    }

    /// Wakes the reconnect loop immediately (network change, user retry, new snapshot).
    public func kick() {
        if let w = wake { wake = nil; w.resume() }
    }

    private func runLoop() async {
        var backoff = 0.5
        while running && !Task.isCancelled {
            guard let pairing, let psk = pairing.pskData else {
                await sleepOrKick(.seconds(3600))
                continue
            }
            state.connection = .connecting
            publish()
            do {
                let c = try await connect(pairing, psk: psk)
                conn = c
                backoff = 0.5
                try await session(c)
                state.connection = .offline(nil)
            } catch is CancellationError {
                break
            } catch {
                state.connection = .offline(error.localizedDescription)
            }
            conn = nil
            state.uploading = nil
            publish()
            guard running else { break }
            let jitter = Double.random(in: 0...(backoff / 2))
            await sleepOrKick(.milliseconds(Int((backoff + jitter) * 1000)))
            // LAN peer and the loop only runs while the app is in the foreground: retry often so a Mac restart or
            // wake is picked up within seconds (a 30 s cap made reconnects take ~50 s on device).
            backoff = min(backoff * 2, 4)
        }
    }

    private func sleepOrKick(_ d: Duration) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                await self?.waitForKick()
            }
            group.addTask { try? await Task.sleep(for: d) }
            await group.next()
            group.cancelAll()
            kick()
        }
    }

    private func waitForKick() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            if let old = wake { old.resume() }
            wake = c
        }
    }

    private func connect(_ p: PairingPayload, psk: Data) async throws -> FramedConnection {
        let direct = p.host.flatMap { h in p.port.flatMap { Endpoints.direct(host: h, port: $0) } }
        if p.name.isEmpty, let direct {
            return try await FramedConnection.connect(to: direct, psk: psk, identity: p.hostId, timeout: .seconds(6))
        }
        do {
            return try await FramedConnection.connect(to: Endpoints.bonjour(name: p.name), psk: psk, identity: p.hostId,
                                                      timeout: .seconds(3))
        } catch {
            // Bonjour blocked or slow: fall back to the address from the pairing code.
            guard let host = p.host, let port = p.port, let ep = Endpoints.direct(host: host, port: port) else { throw error }
            return try await FramedConnection.connect(to: ep, psk: psk, identity: p.hostId, timeout: .seconds(3))
        }
    }

    // MARK: Session

    private func session(_ c: FramedConnection) async throws {
        deferred = []
        fetching = []
        liveInFlight = nil
        try await c.send(.hello(Hello(deviceName: deviceName, readsSince: store.latestReadAt())))
        let pinger = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                try? await c.send(.ping)
            }
        }
        defer { pinger.cancel() }
        var helloDone = false
        for try await frame in c.frames {
            switch frame.kind {
            case .chunk:
                guard helloDone else { throw ProtocolError.invalid("chunk before hello.ok") }
                try await handleChunk(try Chunk(frame: frame), conn: c)
            case .control:
                let (_, message) = try Wire.decode(frame)
                if !helloDone {
                    guard case .helloOK(let ok) = message else {
                        if case .error(let e) = message { throw ArrakisError.io(e.message) }
                        throw ProtocolError.invalid("expected hello.ok")
                    }
                    guard ok.protocolVersion == wireVersion else { throw ProtocolError.unsupportedVersion(ok.protocolVersion) }
                    helloDone = true
                    state.connection = .connected(hostName: ok.hostName)
                    state.projects = ok.projects
                    state.lastError = nil
                    publish()
                    try await uploadNextPending(c)
                    try await resumeDownloads(c)
                    try await sendLiveIfIdle(c)
                    continue
                }
                try await handle(message, conn: c)
            }
        }
    }

    private func handle(_ message: Message, conn c: FramedConnection) async throws {
        switch message {
        case .snapshotNeed(let need):
            try await sendChunks(need, conn: c)
        case .snapshotAck(let ack) where ack.snapshotId == liveInFlight?.manifest.snapshotId:
            if liveLatest?.manifest.snapshotId == ack.snapshotId { liveLatest = nil }
            liveInFlight = nil
            state.liveSyncedAt = Date()
            publish()
            try await sendLiveIfIdle(c)
        case .snapshotAck(let ack):
            try store.markAcked(ack.snapshotId, at: ack.receivedAt)
            state.uploading = nil
            refresh()
            try await uploadNextPending(c)
        case .snapshotRead(let r):
            try store.markRead(r.snapshotId, at: r.readAt)
            refresh()
        case .imageAvailable(let a):
            try await receiveAvailable(a.manifest, conn: c)
        case .agentLayer(let layer):
            // Resent after every reconnect: the same layer (or one the user already cleared) is ignored.
            guard state.agentLayers[layer.canvasId]?.layerId != layer.layerId else { return }
            try store.saveAgentLayer(layer)
            state.agentLayers[layer.canvasId] = layer
            publish()
        case .ping:
            try await c.send(.pong)
        case .pong:
            break
        case .error(let e):
            state.lastError = e.message
            if let id = e.correlationId, id == liveInFlight?.manifest.snapshotId {
                // A rejected live frame is dropped; the next stroke sends a fresh one.
                liveInFlight = nil
                try await sendLiveIfIdle(c)
            } else if let id = e.correlationId, id == state.uploading {
                // Offer-scoped failure: unblock the queue. Permanent errors are never resent automatically;
                // retryable ones wait for the next session.
                if e.retryable { deferred.insert(id) } else { conflicted.insert(id) }
                state.uploading = nil
                publish()
                try await uploadNextPending(c)
            } else if let id = e.correlationId, fetching.contains(id) {
                fetching.remove(id) // the next announce or reconnect retries it
            }
            publish()
        default:
            throw ProtocolError.invalid("unexpected \(message.type) from Mac")
        }
    }

    // MARK: Upload

    /// Commits a snapshot locally (durable "Saved on iPad"), then uploads when connected.
    public func commit(_ manifest: SnapshotManifest, files: [String: Data]) async throws {
        try store.savePending(manifest, files: files)
        refresh()
        if let c = conn, state.uploading == nil, case .connected = state.connection {
            try? await uploadNextPending(c)
        } else {
            kick()
        }
    }

    /// Streams the current canvas to the Mac while the user draws. Only the newest update is kept;
    /// at most one is in flight, so a slow link sends fewer, fresher frames instead of queueing.
    public func pushLive(_ manifest: SnapshotManifest, files: [String: Data]) async {
        liveLatest = LiveUpdate(manifest: manifest, files: files)
        guard let c = conn, case .connected = state.connection else { return }
        do { try await sendLiveIfIdle(c) } catch { state.lastError = "Live sync: \(error.localizedDescription)"; publish() }
    }

    private func sendLiveIfIdle(_ c: FramedConnection) async throws {
        guard liveInFlight == nil, let next = liveLatest else { return }
        liveInFlight = next
        let refs = next.manifest.files.sorted(by: { $0.key < $1.key }).map { name, hash in
            FileRef(name: name, sha256: hash, size: next.files[name]?.count ?? 0)
        }
        try await c.send(.snapshotOffer(SnapshotOffer(manifest: next.manifest, files: refs, live: true)))
    }

    private func uploadNextPending(_ c: FramedConnection) async throws {
        guard state.uploading == nil,
              let next = store.pending().first(where: { !conflicted.contains($0.id) && !deferred.contains($0.id) }) else { return }
        state.uploading = next.id
        publish()
        var refs: [FileRef] = []
        for (name, hash) in next.manifest.files.sorted(by: { $0.key < $1.key }) {
            let url = try store.snapshotFileURL(next.id, name: name)
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            refs.append(FileRef(name: name, sha256: hash, size: size))
        }
        try await c.send(.snapshotOffer(SnapshotOffer(manifest: next.manifest, files: refs)))
    }

    private func sendChunks(_ need: SnapshotNeed, conn c: FramedConnection) async throws {
        if let live = liveInFlight, live.manifest.snapshotId == need.snapshotId {
            for entry in need.files {
                guard let name = live.manifest.files.first(where: { $0.value == entry.sha256 })?.key,
                      let data = live.files[name] else { throw ProtocolError.invalid("Mac asked for an unknown live file") }
                guard entry.offset >= 0, entry.offset <= data.count else { throw ProtocolError.invalid("need offset") }
                if data.isEmpty {
                    try await c.send(try Chunk(hash: entry.sha256, offset: 0, total: 0, data: Data()).frame())
                }
                var offset = entry.offset
                while offset < data.count {
                    let end = min(offset + FrameLimits.maxChunkData, data.count)
                    try await c.send(try Chunk(hash: entry.sha256, offset: offset, total: data.count,
                                               data: data.subdata(in: offset..<end)).frame())
                    offset = end
                }
            }
            return
        }
        let pending = store.pending().first { $0.id == need.snapshotId }
        guard let item = pending else { return }
        for entry in need.files {
            guard let name = item.manifest.files.first(where: { $0.value == entry.sha256 })?.key else {
                throw ProtocolError.invalid("Mac asked for an unknown file")
            }
            let url = try store.snapshotFileURL(item.id, name: name)
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let total = Int(try handle.seekToEnd())
            guard entry.offset >= 0, entry.offset <= total else { throw ProtocolError.invalid("need offset") }
            try handle.seek(toOffset: UInt64(entry.offset))
            var offset = entry.offset
            if total == 0 {
                try await c.send(try Chunk(hash: entry.sha256, offset: 0, total: 0, data: Data()).frame())
            }
            while offset < total {
                let data = try handle.read(upToCount: FrameLimits.maxChunkData) ?? Data()
                guard !data.isEmpty else { break }
                try await c.send(try Chunk(hash: entry.sha256, offset: offset, total: total, data: data).frame())
                offset += data.count
            }
        }
    }

    // MARK: Download

    private func receiveAvailable(_ m: OutboxManifest, conn c: FramedConnection) async throws {
        guard isValidID(m.imageId), isAllowedPayloadName(m.fileName), m.byteCount <= ImageLimits.maxBytes,
              m.pixelWidth * m.pixelHeight <= ImageLimits.maxPixels else {
            throw ProtocolError.invalid("image manifest out of bounds")
        }
        if let existing = store.inboxItem(m.imageId) {
            // Duplicate announce (e.g. after reconnect): ack if we already have it, else resume.
            if existing.isDownloaded {
                try await c.send(.imageAck(ImageAck(imageId: m.imageId)))
            } else {
                try await fetch(m.imageId, sha256: m.sha256, conn: c)
            }
            return
        }
        try store.saveInbox(InboxItem(manifest: m))
        refresh()
        try await fetch(m.imageId, sha256: m.sha256, conn: c)
    }

    private func resumeDownloads(_ c: FramedConnection) async throws {
        for item in store.inbox() where !item.isDownloaded {
            try await fetch(item.id, sha256: item.manifest.sha256, conn: c)
        }
    }

    /// Requests an image from where the local partial ends. `force` re-requests even if a fetch is in flight
    /// (out-of-order or corrupt data).
    private func fetch(_ imageId: String, sha256: String, offset: Int? = nil, force: Bool = false, conn c: FramedConnection) async throws {
        guard force || !fetching.contains(imageId) else { return }
        fetching.insert(imageId)
        try await c.send(.imageFetch(ImageFetch(imageId: imageId, offset: offset ?? store.assembler.receivedBytes(sha256))))
    }

    private func handleChunk(_ chunk: Chunk, conn c: FramedConnection) async throws {
        guard let item = store.inbox().first(where: { $0.manifest.sha256 == chunk.hash && !$0.isDownloaded }) else {
            return // Already complete or unknown: ignore stray chunk.
        }
        guard chunk.total == item.manifest.byteCount else { throw ProtocolError.invalid("chunk size disagrees with manifest") }
        do {
            switch try store.assembler.append(hash: chunk.hash, offset: chunk.offset, bytes: chunk.data, totalSize: chunk.total) {
            case .partial:
                return
            case .outOfOrder(let expected):
                try await fetch(item.id, sha256: chunk.hash, offset: expected, force: true, conn: c)
            case .complete(let url):
                fetching.remove(item.id)
                try store.completeDownload(item.id, from: url, at: Date())
                refresh()
                try await c.send(.imageAck(ImageAck(imageId: item.id)))
            }
        } catch ArrakisError.hashMismatch {
            try await fetch(item.id, sha256: chunk.hash, offset: 0, force: true, conn: c)
        }
    }

    // MARK: Local updates from the UI

    public func markOpened(_ imageId: String, canvasId: String) throws {
        guard var item = store.inboxItem(imageId) else { throw ArrakisError.notFound("inbox item \(imageId)") }
        if item.openedAt == nil { item.openedAt = Date() }
        item.canvasId = canvasId
        try store.saveInbox(item)
        refresh()
    }

    public func clearHistory() throws { try store.clearHistory(); refresh() }
    public func clearInbox() throws { try store.clearInbox(); refresh() }

    /// The user removed the agent's marks. Keeps the layer ID so the Mac's resend after a reconnect stays ignored.
    public func clearAgentLayer(canvasId: String) throws {
        guard var layer = state.agentLayers[canvasId] else { return }
        layer.marks = []
        layer.message = nil
        try store.saveAgentLayer(layer)
        state.agentLayers[canvasId] = layer
        publish()
    }

    /// The canvas grew left/up and its content moved by (dx, dy): agent marks move with it.
    public func shiftAgentLayer(canvasId: String, dx: Double, dy: Double) throws {
        guard var layer = state.agentLayers[canvasId], !layer.marks.isEmpty, dx != 0 || dy != 0 else { return }
        for i in layer.marks.indices {
            layer.marks[i].from = [layer.marks[i].from[0] + dx, layer.marks[i].from[1] + dy]
            if let t = layer.marks[i].to { layer.marks[i].to = [t[0] + dx, t[1] + dy] }
        }
        try store.saveAgentLayer(layer)
        state.agentLayers[canvasId] = layer
        publish()
    }

    public func refresh() {
        state.history = store.history()
        state.inbox = store.inbox()
        state.agentLayers = store.agentLayers()
        publish()
    }

    private func publish() { stateContinuation.yield(state) }
}
