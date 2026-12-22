import Foundation
import Network
import Security
import ArrakisProtocol

public enum TransportError: Error, LocalizedError, Equatable {
    case notReady(String)
    case closed
    case timeout
    case listenerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notReady(let m): "Connection failed: \(m)"
        case .closed: "Connection closed"
        case .timeout: "Connection timed out"
        case .listenerFailed(let m): "Listener failed: \(m)"
        }
    }
}

public enum TransportSecurity {
    /// TLS with a pre-shared key: both peers must hold the same 32-byte key or the handshake fails.
    /// Network.framework exposes PSK via TLS 1.2 PSK cipher suites (AES-GCM), which we pin here.
    public static func parameters(psk: Data, identity: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        let key = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        let ident = Data(identity.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(sec, key as __DispatchData, ident as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(sec, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.connectionTimeout = 10
        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = false
        return params
    }
}

/// Length-prefixed frame stream over an `NWConnection`. One reader loop, serialized writes.
public final class FramedConnection: @unchecked Sendable {
    public let connection: NWConnection
    private let queue: DispatchQueue
    // Mutated only on `queue`.
    private var decoder = FrameDecoder()
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var started = false
    private var finished = false

    public let frames: AsyncThrowingStream<Frame, Error>
    private let continuation: AsyncThrowingStream<Frame, Error>.Continuation

    public init(connection: NWConnection, label: String = "arrakis.connection") {
        self.connection = connection
        self.queue = DispatchQueue(label: label)
        var c: AsyncThrowingStream<Frame, Error>.Continuation!
        // Unbounded is safe here: every file is capped at 25 MiB and senders await each chunk.
        frames = AsyncThrowingStream(bufferingPolicy: .unbounded) { c = $0 }
        continuation = c
        continuation.onTermination = { [weak self] _ in self?.cancel() }
    }

    public static func connect(to endpoint: NWEndpoint, psk: Data, identity: String,
                               timeout: Duration = .seconds(10)) async throws -> FramedConnection {
        let conn = NWConnection(to: endpoint, using: TransportSecurity.parameters(psk: psk, identity: identity))
        let framed = FramedConnection(connection: conn)
        try await framed.start(timeout: timeout)
        return framed
    }

    /// Starts the connection and returns once TLS is established.
    public func start(timeout: Duration = .seconds(10)) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    self.queue.async {
                        guard !self.started else {
                            cont.resume(throwing: TransportError.notReady("already started"))
                            return
                        }
                        self.started = true
                        self.readyContinuation = cont
                        // Strong capture is broken in fail(), which clears the handler.
                        self.connection.stateUpdateHandler = { state in self.handle(state) }
                        self.connection.start(queue: self.queue)
                    }
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw TransportError.timeout
            }
            do {
                try await group.next()
                group.cancelAll()
            } catch {
                group.cancelAll()
                cancel()
                throw error
            }
        }
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            if let c = readyContinuation { readyContinuation = nil; c.resume() }
            receiveLoop()
        case .waiting(let error):
            // TLS failures (wrong key) and unreachable hosts surface here; fail fast and let the caller retry.
            fail(TransportError.notReady(error.localizedDescription))
        case .failed(let error):
            fail(TransportError.notReady(error.localizedDescription))
        case .cancelled:
            fail(TransportError.closed)
        default:
            break
        }
    }

    private func fail(_ error: Error) {
        if let c = readyContinuation { readyContinuation = nil; c.resume(throwing: error) }
        if !finished {
            finished = true
            if case TransportError.closed = error { continuation.finish() } else { continuation.finish(throwing: error) }
        }
        if connection.state != .cancelled { connection.cancel() }
        connection.stateUpdateHandler = nil
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do {
                    for frame in try self.decoder.append(data) { self.continuation.yield(frame) }
                } catch {
                    self.fail(error)
                    return
                }
            }
            if let error { self.fail(TransportError.notReady(error.localizedDescription)); return }
            if isComplete { self.fail(TransportError.closed); return }
            self.receiveLoop()
        }
    }

    public func send(_ frame: Frame) async throws {
        let data = frame.encoded()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: TransportError.notReady(error.localizedDescription)) } else { cont.resume() }
            })
        }
    }

    public func send(_ message: Message) async throws {
        try await send(try Wire.encode(message))
    }

    public func cancel() {
        queue.async { self.fail(TransportError.closed) }
    }

    public var remoteDescription: String { "\(connection.endpoint)" }
}

/// TLS-PSK listener advertised over Bonjour (Mac side).
public final class FrameListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "arrakis.listener")
    private var readyContinuation: CheckedContinuation<UInt16, Error>?
    private let onFailure: (@Sendable (String) -> Void)?
    private var stopped = false

    /// `onFailure` fires once if the listener dies after it was ready (e.g. network stack reset), so the owner can restart it.
    public init(psk: Data, hostId: String, serviceName: String?, port: UInt16? = nil,
                onFailure: (@Sendable (String) -> Void)? = nil,
                onConnection: @escaping @Sendable (FramedConnection) -> Void) throws {
        self.onFailure = onFailure
        let params = TransportSecurity.parameters(psk: psk, identity: hostId)
        params.allowLocalEndpointReuse = true
        if let port, let p = NWEndpoint.Port(rawValue: port) {
            listener = try NWListener(using: params, on: p)
        } else {
            listener = try NWListener(using: params)
        }
        if let serviceName {
            let txt = NWTXTRecord([Bonjour.hostIdKey: hostId, Bonjour.versionKey: String(wireVersion)])
            listener.service = NWListener.Service(name: serviceName, type: Bonjour.serviceType, domain: nil, txtRecord: txt)
        }
        listener.newConnectionHandler = { conn in onConnection(FramedConnection(connection: conn, label: "arrakis.host.conn")) }
    }

    /// Starts listening and returns the bound port.
    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            queue.async {
                self.readyContinuation = cont
                // Strong capture is broken in stop(), which clears the handler.
                self.listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if let c = self.readyContinuation {
                            self.readyContinuation = nil
                            c.resume(returning: self.listener.port?.rawValue ?? 0)
                        }
                    case .failed(let error), .waiting(let error):
                        // A waiting listener never accepts; treat it like failure and let the owner rebind.
                        self.finish(TransportError.listenerFailed(error.localizedDescription))
                    case .cancelled:
                        self.finish(TransportError.listenerFailed("listener cancelled"))
                    default: break
                    }
                }
                self.listener.start(queue: self.queue)
            }
        }
    }

    /// Runs on `queue`. Resolves a pending start, or reports a post-ready failure once.
    private func finish(_ error: TransportError) {
        if let c = readyContinuation {
            readyContinuation = nil
            c.resume(throwing: error)
        } else if !stopped {
            onFailure?(error.localizedDescription)
        }
        if !stopped {
            stopped = true
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
        }
    }

    public func stop() {
        queue.async {
            self.stopped = true
            if let c = self.readyContinuation {
                self.readyContinuation = nil
                c.resume(throwing: TransportError.listenerFailed("listener stopped"))
            }
            self.listener.cancel()
            self.listener.stateUpdateHandler = nil
            self.listener.newConnectionHandler = nil
        }
    }

    public var port: UInt16? { listener.port?.rawValue }
}

public enum Endpoints {
    public static func bonjour(name: String) -> NWEndpoint {
        .service(name: name, type: Bonjour.serviceType, domain: "local.", interface: nil)
    }

    public static func direct(host: String, port: UInt16) -> NWEndpoint? {
        guard let p = NWEndpoint.Port(rawValue: port) else { return nil }
        return .hostPort(host: NWEndpoint.Host(host), port: p)
    }
}
