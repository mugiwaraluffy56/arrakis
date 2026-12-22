import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ArrakisClient
import ArrakisCore
import ArrakisHost
import ArrakisProtocol

/// Host + client over real TLS-PSK on loopback.
@Suite(.serialized) struct LinkTests {
    struct Rig {
        let storage: ArrakisStorage
        let host: HostService
        let client: SyncClient
        let port: UInt16
        let pairing: PairingPayload
    }

    static func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("arrakis-it-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func png(_ w: Int, _ h: Int) throws -> Data {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Noise so the PNG doesn't compress to a single chunk.
        for y in stride(from: 0, to: h, by: 4) {
            for x in stride(from: 0, to: w, by: 4) {
                ctx.setFillColor(CGColor(red: .random(in: 0...1), green: .random(in: 0...1), blue: .random(in: 0...1), alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: 4, height: 4))
            }
        }
        return try ImageTools.pngData(ctx.makeImage()!)
    }

    static func makeRig(clientPSK: Data? = nil) async throws -> Rig {
        let storage = ArrakisStorage(root: try tempDir())
        let psk = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let hostId = UUID().uuidString
        let host = HostService(storage: storage, hostId: hostId, psk: psk, serviceName: nil, hostName: "Test Mac",
                               pollInterval: .milliseconds(100))
        let port = try await host.start()
        let client = SyncClient(store: ClientStore(root: try tempDir()), deviceName: "Test iPad")
        try await client.setup()
        let pairing = PairingPayload(hostId: hostId, psk: clientPSK ?? psk, name: "", host: "127.0.0.1", port: port)
        return Rig(storage: storage, host: host, client: client, port: port, pairing: pairing)
    }

    static func snapshot(_ files: [String: Data], replyTo: String? = nil) -> SnapshotManifest {
        SnapshotManifest(note: "move the button", canvas: CanvasSize(width: 300, height: 200),
                         exportRect: Rect(x: 0, y: 0, width: 300, height: 200), exportScale: 2, replyTo: replyTo,
                         files: files.mapValues(sha256Hex))
    }

    /// Polls until `condition` holds or fails after `timeout`.
    static func eventually(_ what: String, timeout: Duration = .seconds(10),
                           _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("timed out waiting for \(what)")
        throw CancellationError()
    }

    @Test func liveUpdatesCoalesceAndKeepOnlyTheNewest() async throws {
        let rig = try await Self.makeRig()
        defer { Task { await rig.client.stop(); await rig.host.stop() } }
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Self.eventually("connected") {
            if case .connected = await rig.client.currentState().connection { return true }
            return false
        }
        let original = try Self.png(400, 300) // shared by every frame, like a base screenshot
        var last: SnapshotManifest?
        for i in 0..<8 {
            let files = ["composite.png": try Self.png(300, 200), "original.png": original]
            var m = Self.snapshot(files)
            m.createdAt = Date(timeIntervalSince1970: 1_800_000_000 + Double(i))
            last = m
            await rig.client.pushLive(m, files: files)
        }
        let liveStore = SnapshotStore.live(rig.storage)
        try await Self.eventually("newest live frame on Mac") { liveStore.list().first?.snapshotId == last?.snapshotId }
        #expect(liveStore.list().count <= 2)
        // Live frames never enter the durable queue or the committed store.
        #expect(rig.client.store.pending().isEmpty && rig.client.store.history().isEmpty)
        #expect(SnapshotStore(storage: rig.storage).list().isEmpty)
        #expect(try liveStore.fileData(last!.snapshotId, name: "original.png") == original)
        #expect(await rig.client.currentState().liveSyncedAt != nil)
    }

    @Test func snapshotReachesMacAndReadReceiptReturns() async throws {
        let rig = try await Self.makeRig()
        defer { Task { await rig.client.stop(); await rig.host.stop() } }
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Self.eventually("connected") {
            if case .connected = await rig.client.currentState().connection { return true }
            return false
        }
        let composite = try Self.png(600, 400) // multi-chunk
        let m = Self.snapshot(["composite.png": composite])
        try await rig.client.commit(m, files: ["composite.png": composite])
        let store = SnapshotStore(storage: rig.storage)
        try await Self.eventually("snapshot on Mac") { store.exists(m.snapshotId) }
        #expect(try store.fileData(m.snapshotId, name: "composite.png") == composite)
        try await Self.eventually("ack on iPad") {
            await rig.client.currentState().history.first?.status == .onMac
        }
        try ReadLog(url: rig.storage.readsLog).append(.init(snapshotId: m.snapshotId, readAt: Date()))
        try await Self.eventually("seen on iPad") {
            await rig.client.currentState().history.first?.status == .seen
        }
        #expect(await rig.host.currentState().connectedDevice == "Test iPad")
        #expect(HostStatus.read(rig.storage)?.ipadConnected == true)
    }

    @Test func offlineCommitIsDeliveredOnConnect() async throws {
        let rig = try await Self.makeRig()
        defer { Task { await rig.client.stop(); await rig.host.stop() } }
        let composite = try Self.png(50, 50)
        let m = Self.snapshot(["composite.png": composite])
        try await rig.client.commit(m, files: ["composite.png": composite])
        #expect(await rig.client.currentState().history.first?.status == .pending)
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Self.eventually("delivered") { SnapshotStore(storage: rig.storage).exists(m.snapshotId) }
    }

    @Test func agentImageReachesInboxAndIsMovedToSent() async throws {
        let rig = try await Self.makeRig()
        defer { Task { await rig.client.stop(); await rig.host.stop() } }
        let outbox = OutboxStore(storage: rig.storage)
        let img = try Self.png(800, 500)
        let queued = try outbox.enqueue(imageData: img, message: "Mark what to change", capture: CaptureInfo(dpr: 2),
                                        elements: nil, project: nil)
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Self.eventually("downloaded") {
            await rig.client.currentState().inbox.first?.isDownloaded == true
        }
        let item = try #require(await rig.client.currentState().inbox.first)
        #expect(item.manifest.message == "Mark what to change")
        #expect(try Data(contentsOf: rig.client.store.inboxImageURL(item)) == img)
        try await Self.eventually("moved to sent") { outbox.pending().isEmpty }
        #expect(outbox.sentItems().map(\.imageId) == [queued.imageId])
    }

    @Test func agentLayerReachesIPadAndAClearSurvivesReconnect() async throws {
        let rig = try await Self.makeRig()
        defer { Task { await rig.client.stop(); await rig.host.stop() } }
        let canvasId = UUID().uuidString
        let layer = AgentLayer(canvasId: canvasId, message: "here", marks: [
            AgentMark(kind: .ellipse, from: [10, 10], to: [80, 60], text: "this one"),
            AgentMark(kind: .arrow, from: [200, 200], to: [90, 70]),
        ])
        try AgentLayerStore(storage: rig.storage).save(layer)
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Self.eventually("layer delivered") {
            await rig.client.currentState().agentLayers[canvasId]?.layerId == layer.layerId
        }
        #expect(await rig.client.currentState().agentLayers[canvasId]?.marks.count == 2)
        #expect(rig.client.store.agentLayers()[canvasId]?.message == "here")

        // The user clears it; the host resends the same layer after a reconnect and it must stay cleared.
        try await rig.client.clearAgentLayer(canvasId: canvasId)
        await rig.client.stop()
        await rig.client.start()
        try await Self.eventually("reconnected") {
            if case .connected = await rig.client.currentState().connection { return true }
            return false
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(await rig.client.currentState().agentLayers[canvasId]?.marks.isEmpty == true)

        // A newer layer from the agent replaces it.
        let next = AgentLayer(canvasId: canvasId, message: nil, marks: [AgentMark(kind: .text, from: [5, 5], text: "ok")])
        try AgentLayerStore(storage: rig.storage).save(next)
        try await Self.eventually("new layer delivered") {
            await rig.client.currentState().agentLayers[canvasId]?.layerId == next.layerId
        }
    }

    @Test func wrongKeyNeverConnects() async throws {
        let rig = try await Self.makeRig(clientPSK: Data(repeating: 1, count: 32))
        defer { Task { await rig.client.stop(); await rig.host.stop() } }
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Task.sleep(for: .seconds(2))
        if case .connected = await rig.client.currentState().connection { Issue.record("connected with wrong key") }
        #expect(await rig.host.currentState().connectedDevice == nil)
    }

    @Test func duplicateAfterLostAckYieldsOneSnapshot() async throws {
        let rig = try await Self.makeRig()
        defer { Task { await rig.client.stop(); await rig.host.stop() } }
        let composite = try Self.png(40, 40)
        let m = Self.snapshot(["composite.png": composite])
        // Simulate: Mac committed, but ACK never reached the iPad (still pending locally).
        let dir = try Self.tempDir()
        let f = dir.appendingPathComponent("c.png")
        try composite.write(to: f)
        try SnapshotStore(storage: rig.storage).commit(m, files: ["composite.png": f])
        try await rig.client.commit(m, files: ["composite.png": composite])
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Self.eventually("acked") { await rig.client.currentState().history.first?.status == .onMac }
        #expect(SnapshotStore(storage: rig.storage).list().count == 1)
    }

    @Test func interruptedUploadResumesFromPartial() async throws {
        let rig = try await Self.makeRig()
        defer { Task { await rig.client.stop(); await rig.host.stop() } }
        let composite = try Self.png(700, 700)
        let m = Self.snapshot(["composite.png": composite])
        // Simulate an earlier connection that delivered the first 300 KB before dropping.
        let assembler = ChunkAssembler(dir: rig.storage.incoming)
        _ = try assembler.append(hash: sha256Hex(composite), offset: 0, bytes: composite.prefix(300_000), totalSize: composite.count)
        try await rig.client.commit(m, files: ["composite.png": composite])
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Self.eventually("committed") { SnapshotStore(storage: rig.storage).exists(m.snapshotId) }
        #expect(try SnapshotStore(storage: rig.storage).fileData(m.snapshotId, name: "composite.png") == composite)
        #expect(!assembler.isComplete(sha256Hex(composite)))
    }

    @Test func corruptPartialIsDiscardedAndResent() async throws {
        let rig = try await Self.makeRig()
        defer { Task { await rig.client.stop(); await rig.host.stop() } }
        let composite = try Self.png(300, 300)
        let hash = sha256Hex(composite)
        let m = Self.snapshot(["composite.png": composite])
        // Corrupt bytes at the start of the partial: final hash will mismatch, forcing a restart from 0.
        var bad = composite.prefix(1000)
        bad[bad.startIndex] ^= 0xFF
        _ = try ChunkAssembler(dir: rig.storage.incoming).append(hash: hash, offset: 0, bytes: bad, totalSize: composite.count)
        try await rig.client.commit(m, files: ["composite.png": composite])
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Self.eventually("committed after restart") { SnapshotStore(storage: rig.storage).exists(m.snapshotId) }
        #expect(try SnapshotStore(storage: rig.storage).fileData(m.snapshotId, name: "composite.png") == composite)
    }

    @Test func reconnectsAfterHostRestart() async throws {
        let rig = try await Self.makeRig()
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Self.eventually("connected") {
            if case .connected = await rig.client.currentState().connection { return true }
            return false
        }
        await rig.host.stop()
        try await Self.eventually("offline") {
            if case .connected = await rig.client.currentState().connection { return false }
            return true
        }
        // Restart a host on the same port and key (Mac wake / app relaunch).
        let host2 = HostService(storage: rig.storage, hostId: rig.pairing.hostId, psk: rig.pairing.pskData!, serviceName: nil,
                                hostName: "Test Mac", port: rig.port, pollInterval: .milliseconds(100))
        #expect(try await host2.start() == rig.port)
        await rig.client.kick()
        try await Self.eventually("reconnected", timeout: .seconds(40)) {
            if case .connected = await rig.client.currentState().connection { return true }
            return false
        }
        await rig.client.stop()
        await host2.stop()
    }
}
