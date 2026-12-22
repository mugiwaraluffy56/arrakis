import Foundation
import Testing
import ArrakisClient
import ArrakisCore
import ArrakisHost
import ArrakisProtocol

/// F06 fault matrix over the real TLS link (docs/failures.md).
@Suite(.serialized) struct ReliabilityTests {
    typealias L = LinkTests

    static func connected(_ c: SyncClient) async -> Bool {
        if case .connected = await c.currentState().connection { return true }
        return false
    }

    @Test func fiftyLoopsWithHostRestartsLoseNothingAndDuplicateNothing() async throws {
        let rig = try await L.makeRig()
        var host = rig.host
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        var committed: [String] = []
        let composite = try L.png(256, 256)
        for i in 0..<50 {
            let m = L.snapshot(["composite.png": composite])
            try await rig.client.commit(m, files: ["composite.png": composite])
            committed.append(m.snapshotId)
            if i % 10 == 9 {
                // Kill the Mac side mid-stream and bring it back on the same port/key.
                await host.stop()
                host = HostService(storage: rig.storage, hostId: rig.pairing.hostId, psk: rig.pairing.pskData!, serviceName: nil,
                                   hostName: "Test Mac", port: rig.port, pollInterval: .milliseconds(100))
                _ = try await host.start()
                await rig.client.kick()
            }
        }
        let store = SnapshotStore(storage: rig.storage)
        try await L.eventually("all 50 on Mac", timeout: .seconds(60)) { committed.allSatisfy(store.exists) }
        try await L.eventually("all acked", timeout: .seconds(30)) {
            await rig.client.currentState().history.allSatisfy { $0.status == .onMac }
        }
        #expect(store.list().count == 50)
        #expect(Set(store.list().map(\.snapshotId)) == Set(committed))
        await rig.client.stop()
        await host.stop()
    }

    @Test func pendingSurvivesIPadRelaunch() async throws {
        let rig = try await L.makeRig()
        defer { Task { await rig.host.stop() } }
        let composite = try L.png(64, 64)
        let m = L.snapshot(["composite.png": composite])
        try await rig.client.commit(m, files: ["composite.png": composite]) // offline: never connected
        await rig.client.stop()
        // App killed and relaunched: a fresh client on the same on-disk store.
        let relaunched = SyncClient(store: ClientStore(root: rig.client.store.root), deviceName: "Test iPad")
        try await relaunched.setup()
        #expect(await relaunched.currentState().history.first?.status == .pending)
        await relaunched.setPairing(rig.pairing)
        await relaunched.start()
        try await L.eventually("delivered after relaunch") { SnapshotStore(storage: rig.storage).exists(m.snapshotId) }
        await relaunched.stop()
    }

    @Test func unpairKeepsPendingAndRepairDeliversIt() async throws {
        let rig = try await L.makeRig()
        await rig.host.stop()
        // Mac rotated its key (Unpair): old pairing can no longer connect.
        let newKey = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let host2 = HostService(storage: rig.storage, hostId: rig.pairing.hostId, psk: newKey, serviceName: nil,
                                hostName: "Test Mac", port: rig.port, pollInterval: .milliseconds(100))
        _ = try await host2.start()
        let composite = try L.png(64, 64)
        let m = L.snapshot(["composite.png": composite])
        try await rig.client.commit(m, files: ["composite.png": composite])
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await Task.sleep(for: .seconds(1.5))
        #expect(!(await Self.connected(rig.client)))
        #expect(!SnapshotStore(storage: rig.storage).exists(m.snapshotId))
        #expect(await rig.client.currentState().history.first?.status == .pending)
        // Re-pair with the new code.
        await rig.client.setPairing(PairingPayload(hostId: rig.pairing.hostId, psk: newKey, name: "", host: "127.0.0.1", port: rig.port))
        try await L.eventually("delivered after re-pair") { SnapshotStore(storage: rig.storage).exists(m.snapshotId) }
        await rig.client.stop()
        await host2.stop()
    }

    @Test func newerSchemaIsRejectedNotStored() throws {
        let storage = ArrakisStorage(root: try L.tempDir())
        try storage.prepare()
        var m = L.snapshot(["composite.png": Data([1])])
        m.schema = manifestSchemaVersion + 1
        #expect(throws: ArrakisError.self) { try SnapshotStore(storage: storage).validate(m) }
    }

    @Test func iPadOfflineAgentImagesArriveInOrderOnReconnect() async throws {
        let rig = try await L.makeRig()
        defer { Task { await rig.client.stop(); await rig.host.stop() } }
        let outbox = OutboxStore(storage: rig.storage)
        var ids: [String] = []
        for i in 0..<3 {
            let m = try outbox.enqueue(imageData: try L.png(100 + i, 80), message: "img \(i)", capture: nil, elements: nil,
                                       project: nil, now: Date(timeIntervalSinceNow: Double(i)))
            ids.append(m.imageId)
        }
        await rig.client.setPairing(rig.pairing)
        await rig.client.start()
        try await L.eventually("all downloaded") {
            let inbox = await rig.client.currentState().inbox
            return inbox.count == 3 && inbox.allSatisfy(\.isDownloaded)
        }
        // Inbox lists newest first.
        #expect(await rig.client.currentState().inbox.map(\.id) == ids.reversed())
        try await L.eventually("outbox drained") { outbox.pending().isEmpty }
    }
}
