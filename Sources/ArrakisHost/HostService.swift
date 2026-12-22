import Foundation
import ArrakisCore
import ArrakisProtocol
import ArrakisTransport

public struct HostState: Sendable, Equatable {
    public var listening = false
    public var port: UInt16?
    public var connectedDevice: String?
    public var lastSnapshot: SnapshotManifest?
    public var lastSentImage: OutboxManifest?
    public var pendingImages = 0
    public var lastError: String?

    public init() {}
}

/// Mac side of the iPad link: accepts one authenticated iPad, stores snapshots, delivers outbox images
/// and relays agent read receipts. Owns `snapshots/`, `incoming/`, `sent/` and `status.json`.
public actor HostService {
    public let storage: ArrakisStorage
    private let snapshots: SnapshotStore
    private let live: SnapshotStore
    private let outbox: OutboxStore
    private let layers: AgentLayerStore
    private let reads: ReadLog
    private let assembler: ChunkAssembler
    private let projects: ProjectRegistry
    private let hostId: String
    private let psk: Data
    private let serviceName: String?
    private let hostName: String
    private let preferredPort: UInt16?
    private let pollInterval: Duration

    private var listener: FrameListener?
    private var session: Session?
    private var pollTask: Task<Void, Never>?
    private var state = HostState()

    public nonisolated let states: AsyncStream<HostState>
    private let stateContinuation: AsyncStream<HostState>.Continuation

    private final class Session: @unchecked Sendable {
        let id = UUID()
        let conn: FramedConnection
        var deviceName: String?
        var helloDone = false
        var offers: [String: SnapshotOffer] = [:]
        var announcedImages: Set<String> = []
        var announcedReads: Set<String> = []
        /// canvasId → layerId already sent this session; every layer is resent after a reconnect (the iPad dedups).
        var announcedLayers: [String: String] = [:]
        var sending: Set<String> = []
        var refetch: [String: ImageFetch] = [:]
        /// Blobs of the last live canvas, kept in `incoming/` so unchanged files (e.g. the base screenshot)
        /// are not re-uploaded on every stroke.
        var liveHashes: Set<String> = []
        var readsSince: Date?
        var task: Task<Void, Never>?
        var lastFrameAt = Date()
        init(conn: FramedConnection) { self.conn = conn }
    }

    public init(storage: ArrakisStorage, hostId: String, psk: Data, serviceName: String?, hostName: String, port: UInt16? = nil,
                pollInterval: Duration = .seconds(1)) {
        self.storage = storage
        self.snapshots = SnapshotStore(storage: storage)
        self.live = SnapshotStore.live(storage)
        self.outbox = OutboxStore(storage: storage)
        self.layers = AgentLayerStore(storage: storage)
        self.reads = ReadLog(url: storage.readsLog)
        self.assembler = ChunkAssembler(dir: storage.incoming)
        self.projects = ProjectRegistry(url: storage.projectsFile)
        self.hostId = hostId
        self.psk = psk
        self.serviceName = serviceName
        self.hostName = hostName
        self.preferredPort = port
        self.pollInterval = pollInterval
        var c: AsyncStream<HostState>.Continuation!
        states = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { c = $0 }
        stateContinuation = c
    }

    public func currentState() -> HostState { state }

    /// Starts listening. Tries the preferred port first and falls back to any free port.
    @discardableResult
    public func start() async throws -> UInt16 {
        try storage.prepare()
        let port: UInt16
        do {
            port = try await startListener(port: preferredPort)
        } catch where preferredPort != nil {
            port = try await startListener(port: nil)
        }
        state.listening = true
        state.port = port
        state.pendingImages = outbox.pending().count
        state.lastSnapshot = snapshots.list().first
        publish()
        writeStatus()
        pollTask = Task { [weak self, pollInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: pollInterval)
                await self?.poll()
            }
        }
        return port
    }

    private func startListener(port: UInt16?) async throws -> UInt16 {
        let l = try FrameListener(psk: psk, hostId: hostId, serviceName: serviceName, port: port,
                                  onFailure: { [weak self] reason in Task { await self?.listenerFailed(reason) } }) { [weak self] conn in
            Task { await self?.accept(conn) }
        }
        let bound = try await l.start()
        listener = l
        return bound
    }

    /// The listener died after start (network reset, interface change): rebind with backoff until it works or we stop.
    private func listenerFailed(_ reason: String) async {
        guard pollTask != nil else { return }
        listener = nil
        state.listening = false
        recordError("Listener stopped: \(reason)")
        writeStatus()
        var delay: Duration = .seconds(1)
        while pollTask != nil, listener == nil {
            try? await Task.sleep(for: delay)
            guard pollTask != nil, listener == nil else { return }
            do {
                let port: UInt16
                do { port = try await startListener(port: state.port ?? preferredPort) } catch { port = try await startListener(port: nil) }
                state.listening = true
                state.port = port
                state.lastError = nil
                publish()
                writeStatus()
            } catch {
                recordError("Cannot restart listener: \(error.localizedDescription)")
                delay = min(delay * 2, .seconds(30))
            }
        }
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
        session?.conn.cancel()
        session?.task?.cancel()
        session = nil
        listener?.stop()
        listener = nil
        state.listening = false
        state.connectedDevice = nil
        publish()
        try? HostStatus(hostRunning: false, ipadConnected: false, deviceName: nil).write(storage)
    }

    // MARK: Connections

    private func accept(_ conn: FramedConnection) async {
        do {
            try await conn.start()
        } catch {
            // Wrong key or aborted handshake: nothing to keep.
            return
        }
        // Single iPad: a new authenticated connection replaces the old one (e.g. after an IP change).
        if let old = session {
            old.conn.cancel()
            old.task?.cancel()
        }
        let s = Session(conn: conn)
        session = s
        s.task = Task { [weak self] in
            do {
                for try await frame in conn.frames {
                    await self?.handle(frame, in: s)
                }
            } catch {
                await self?.recordError("iPad connection: \(error.localizedDescription)")
            }
            await self?.ended(s)
        }
        // Require hello within 10 s.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            await self?.enforceHello(s)
        }
    }

    private func enforceHello(_ s: Session) {
        if !s.helloDone, session?.id == s.id { s.conn.cancel() }
    }

    private func ended(_ s: Session) {
        guard session?.id == s.id else { return }
        session = nil
        state.connectedDevice = nil
        publish()
        writeStatus()
    }

    private func handle(_ frame: Frame, in s: Session) async {
        s.lastFrameAt = Date()
        do {
            switch frame.kind {
            case .chunk:
                guard s.helloDone else { throw ProtocolError.invalid("chunk before hello") }
                try await handleChunk(try Chunk(frame: frame), in: s)
            case .control:
                let (id, message) = try Wire.decode(frame)
                try await handle(message, id: id, in: s)
            }
        } catch let e as ProtocolError {
            await sendError(s, code: "protocol", message: e.localizedDescription, retryable: false)
            if case .unsupportedVersion = e { s.conn.cancel() }
        } catch {
            await sendError(s, code: "host", message: error.localizedDescription, retryable: true)
        }
    }

    private func handle(_ message: Message, id: String, in s: Session) async throws {
        if !s.helloDone {
            guard case .hello(let h) = message else { throw ProtocolError.invalid("expected hello") }
            guard h.protocolVersion == wireVersion else { throw ProtocolError.unsupportedVersion(h.protocolVersion) }
            s.deviceName = String(h.deviceName.prefix(100))
            s.readsSince = h.readsSince
            s.helloDone = true
            try await s.conn.send(.helloOK(HelloOK(hostName: hostName,
                                                   projects: projects.all())))
            state.connectedDevice = s.deviceName
            state.lastError = nil
            publish()
            writeStatus()
            await poll()
            return
        }
        switch message {
        case .snapshotOffer(let offer):
            do {
                try await handleOffer(offer, in: s)
            } catch {
                // Offer-scoped failure: tag it so the iPad can unblock its queue and decide whether to retry.
                let retryable: Bool
                switch error {
                case is ProtocolError: retryable = false
                case let e as ArrakisError:
                    switch e {
                    case .io, .hashMismatch: retryable = true
                    default: retryable = false
                    }
                default: retryable = true
                }
                await sendError(s, code: "rejected", message: "Snapshot rejected: \(error.localizedDescription)",
                                retryable: retryable, correlationId: offer.manifest.snapshotId)
            }
        case .imageFetch(let f):
            // Stream on a separate task so pings and acks keep flowing during a long transfer.
            // A fetch during an in-flight send (resume after out-of-order/corrupt data) runs when that send ends.
            guard !s.sending.contains(f.imageId) else { s.refetch[f.imageId] = f; return }
            s.sending.insert(f.imageId)
            Task { [weak self] in await self?.runSend(f, in: s) }
        case .imageAck(let a):
            try outbox.markSent(a.imageId)
            if let m = try? outbox.manifest(a.imageId) { state.lastSentImage = m }
            state.pendingImages = outbox.pending().count
            publish()
        case .ping: try await s.conn.send(.pong)
        case .pong: break
        case .error(let e): recordError("iPad: \(e.message)")
        case .hello: throw ProtocolError.invalid("duplicate hello")
        default: throw ProtocolError.invalid("unexpected \(message.type) from iPad")
        }
    }

    // MARK: Snapshot upload

    private func handleOffer(_ offer: SnapshotOffer, in s: Session) async throws {
        let m = offer.manifest
        try snapshots.validate(m)
        let byName = Dictionary(offer.files.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        guard Set(byName.keys) == Set(m.files.keys),
              byName.allSatisfy({ m.files[$0.key] == $0.value.sha256 && $0.value.size >= 0 && $0.value.size <= ImageLimits.maxBytes }) else {
            throw ProtocolError.invalid("offer files do not match manifest")
        }
        if offer.live == true {
            // Live updates have fresh IDs and newest wins; no duplicate/conflict handling needed.
            s.offers[m.snapshotId] = offer
            try await requestMissingOrCommit(m.snapshotId, in: s)
            return
        }
        if snapshots.exists(m.snapshotId) {
            // Duplicate after a lost ACK: identical content gets the original receipt.
            let existing = try snapshots.load(m.snapshotId)
            guard try ArrakisJSON.encoder().encode(existing) == ArrakisJSON.encoder().encode(m) else {
                await sendError(s, code: "conflict", message: "snapshot \(m.snapshotId) already exists with different content",
                                retryable: false, correlationId: m.snapshotId)
                return
            }
            try await s.conn.send(.snapshotAck(SnapshotAck(snapshotId: m.snapshotId, receivedAt: existing.createdAt)))
            return
        }
        s.offers[m.snapshotId] = offer
        try await requestMissingOrCommit(m.snapshotId, in: s)
    }

    private func requestMissingOrCommit(_ snapshotId: String, in s: Session) async throws {
        guard let offer = s.offers[snapshotId] else { return }
        let missing = offer.files.filter { !assembler.isComplete($0.sha256) }
        if missing.isEmpty {
            try await commit(offer, in: s)
        } else {
            try await s.conn.send(.snapshotNeed(SnapshotNeed(
                snapshotId: snapshotId,
                files: missing.map { NeedEntry(sha256: $0.sha256, offset: assembler.receivedBytes($0.sha256)) })))
        }
    }

    private func handleChunk(_ chunk: Chunk, in s: Session) async throws {
        guard let (sid, ref) = s.offers.lazy.compactMap({ sid, offer in
            offer.files.first(where: { $0.sha256 == chunk.hash }).map { (sid, $0) }
        }).first else {
            throw ProtocolError.invalid("chunk for a file that was not offered")
        }
        guard chunk.total == ref.size else { throw ProtocolError.invalid("chunk size disagrees with offer") }
        do {
            switch try assembler.append(hash: chunk.hash, offset: chunk.offset, bytes: chunk.data, totalSize: ref.size) {
            case .partial: return
            case .outOfOrder(let expected):
                try await s.conn.send(.snapshotNeed(SnapshotNeed(snapshotId: sid, files: [NeedEntry(sha256: ref.sha256, offset: expected)])))
            case .complete:
                for (id, offer) in s.offers where offer.files.contains(where: { $0.sha256 == chunk.hash }) {
                    try await requestMissingOrCommit(id, in: s)
                }
            }
        } catch ArrakisError.hashMismatch {
            // Corrupt transfer: partial discarded, ask for the whole file again.
            try await s.conn.send(.snapshotNeed(SnapshotNeed(snapshotId: sid, files: [NeedEntry(sha256: ref.sha256, offset: 0)])))
        }
    }

    private func commit(_ offer: SnapshotOffer, in s: Session) async throws {
        let m = offer.manifest
        var urls: [String: URL] = [:]
        for f in offer.files { urls[f.name] = try assembler.completeURL(f.sha256) }
        let isLive = offer.live == true
        try (isLive ? live : snapshots).commit(m, files: urls)
        s.offers[m.snapshotId] = nil
        // Blobs are copied into the snapshot; drop them unless another pending offer (or the live canvas) needs them.
        let stillNeeded = Set(s.offers.values.flatMap { $0.files.map(\.sha256) })
        if isLive {
            let current = Set(offer.files.map(\.sha256))
            for h in s.liveHashes.subtracting(current).subtracting(stillNeeded) { assembler.remove(h) }
            s.liveHashes = current
            live.prune(keep: 2)
        } else {
            for f in offer.files where !stillNeeded.contains(f.sha256) && !s.liveHashes.contains(f.sha256) {
                assembler.remove(f.sha256)
            }
        }
        try await s.conn.send(.snapshotAck(SnapshotAck(snapshotId: m.snapshotId, receivedAt: Date())))
        if !isLive {
            state.lastSnapshot = m
            publish()
        }
    }

    // MARK: Image delivery

    private func runSend(_ first: ImageFetch, in s: Session) async {
        var next: ImageFetch? = first
        while let fetch = next {
            do {
                try await sendImage(fetch, in: s)
            } catch {
                await sendError(s, code: "image", message: "Cannot send image \(fetch.imageId): \(error.localizedDescription)",
                                retryable: true, correlationId: fetch.imageId)
            }
            next = s.refetch.removeValue(forKey: first.imageId)
        }
        s.sending.remove(first.imageId)
    }

    private func sendImage(_ fetch: ImageFetch, in s: Session) async throws {
        let m = try outbox.manifest(fetch.imageId)
        let url = try outbox.imageURL(m)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard fetch.offset >= 0, fetch.offset <= m.byteCount else { throw ProtocolError.invalid("fetch offset") }
        try handle.seek(toOffset: UInt64(fetch.offset))
        var offset = fetch.offset
        while offset < m.byteCount {
            let data = try handle.read(upToCount: FrameLimits.maxChunkData) ?? Data()
            guard !data.isEmpty else { throw ArrakisError.io("image \(m.imageId) shorter than manifest") }
            try await s.conn.send(try Chunk(hash: m.sha256, offset: offset, total: m.byteCount, data: data).frame())
            offset += data.count
            s.lastFrameAt = Date() // the peer is draining our stream, so it is alive
        }
        if m.byteCount == 0 {
            try await s.conn.send(try Chunk(hash: m.sha256, offset: 0, total: 0, data: Data()).frame())
        }
    }

    // MARK: Polling: outbox, read receipts, liveness, status

    // shortcut: 1 s polling instead of FSEvents; adds up to a second of latency to agent → iPad delivery.
    // Switch to DispatchSource directory watching if that latency matters.
    private func poll() async {
        let pending = outbox.pending()
        if state.pendingImages != pending.count {
            state.pendingImages = pending.count
            publish()
        }
        guard let s = session, s.helloDone else { return }
        if Date().timeIntervalSince(s.lastFrameAt) > 45 {
            s.conn.cancel()
            return
        }
        // Mark before the await: poll can re-enter (hello, enqueue) while a send is suspended.
        for m in pending where !s.announcedImages.contains(m.imageId) {
            s.announcedImages.insert(m.imageId)
            do {
                try await s.conn.send(.imageAvailable(ImageAvailable(manifest: m)))
            } catch {
                s.announcedImages.remove(m.imageId)
                recordError("Cannot announce image \(m.imageId): \(error.localizedDescription)")
                // An oversized or unencodable item must not block later ones; a dead connection ends the loop.
                if error is FramingError || error is EncodingError { continue }
                return
            }
        }
        for layer in layers.all() where s.announcedLayers[layer.canvasId] != layer.layerId {
            s.announcedLayers[layer.canvasId] = layer.layerId
            do {
                try await s.conn.send(.agentLayer(layer))
            } catch {
                s.announcedLayers[layer.canvasId] = nil
                recordError("Cannot send agent annotations for canvas \(layer.canvasId): \(error.localizedDescription)")
                if error is FramingError || error is EncodingError { continue }
                return
            }
        }
        // Oldest first, so the iPad's "read" badges and readsSince watermark advance in order.
        for (id, readAt) in reads.firstReads().sorted(by: { $0.value < $1.value }) where !s.announcedReads.contains(id) {
            if let since = s.readsSince, readAt <= since { s.announcedReads.insert(id); continue }
            s.announcedReads.insert(id)
            do {
                try await s.conn.send(.snapshotRead(SnapshotRead(snapshotId: id, readAt: readAt)))
            } catch {
                s.announcedReads.remove(id)
                return
            }
        }
        writeStatus()
    }

    private func writeStatus() {
        do {
            try HostStatus(hostRunning: state.listening, ipadConnected: state.connectedDevice != nil,
                           deviceName: state.connectedDevice).write(storage)
        } catch {
            state.lastError = "Cannot write status: \(error.localizedDescription)"
        }
    }

    private func sendError(_ s: Session, code: String, message: String, retryable: Bool, correlationId: String? = nil) async {
        recordError(message)
        try? await s.conn.send(.error(ErrorMessage(code: code, message: message, retryable: retryable, correlationId: correlationId)))
    }

    private func recordError(_ message: String) {
        state.lastError = message
        publish()
    }

    private func publish() { stateContinuation.yield(state) }

    /// Queues an image from the Mac itself (menu bar send / capture, F09).
    public func enqueueImage(data: Data, message: String?, capture: CaptureInfo?, project: String?) async throws -> OutboxManifest {
        let m = try outbox.enqueue(imageData: data, message: message, capture: capture, elements: nil, project: project)
        await poll()
        return m
    }

    /// Drops the current iPad connection, e.g. after the pairing key was rotated.
    public func disconnect() {
        session?.conn.cancel()
    }
}
