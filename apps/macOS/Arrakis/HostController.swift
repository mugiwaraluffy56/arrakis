import AppKit
import ArrakisCore
import ArrakisHost
import ArrakisProtocol
import CoreImage.CIFilterBuiltins
import Foundation
import Observation
import ServiceManagement

/// Owns the host identity (Keychain), the running `HostService`, and UI-facing state.
@MainActor @Observable
final class HostController {
    static let preferredPort: UInt16 = 52790

    private(set) var state = HostState()
    private(set) var startError: String?
    private(set) var pairingCode: String?
    private(set) var pairingQR: NSImage?
    private(set) var pairingExpiresAt: Date?
    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    var notice: String? {
        didSet {
            noticeTask?.cancel()
            guard notice != nil else { return }
            noticeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { self?.notice = nil }
            }
        }
    }
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    /// What the window shows besides host state: newest canvas (live or Done), last agent read, agent setup.
    struct Activity: Equatable {
        var canvas: SnapshotManifest?
        var canvasIsLive = false
        var canvasURL: URL?
        var lastReadAt: Date?
        var claudeConnected = false
        var codexConnected = false
    }
    private(set) var activity = Activity()
    @ObservationIgnored private var activityTask: Task<Void, Never>?

    let storage = ArrakisStorage(root: ArrakisStorage.defaultRoot())
    private let keychain = KeychainStore(service: "dev.arrakis.host")
    private var host: HostService?
    private var observeTask: Task<Void, Never>?
    private var pairingHideTask: Task<Void, Never>?

    var mcpPath: String { storage.root.appendingPathComponent("bin/arrakis-mcp").path }
    var mcpInstalled: Bool { FileManager.default.isExecutableFile(atPath: mcpPath) }

    var serviceName: String { Host.current().localizedName ?? "Arrakis Mac" }

    func start() async {
        // Arrakis is useless unless the host runs, so it starts at login by default; the menu toggle opts out.
        if !UserDefaults.standard.bool(forKey: "loginItemDefaulted") {
            UserDefaults.standard.set(true, forKey: "loginItemDefaulted")
            setLaunchAtLogin(true)
        }
        do {
            let (hostId, psk) = try identity()
            let service = HostService(storage: storage, hostId: hostId, psk: psk, serviceName: serviceName,
                                      hostName: serviceName, port: Self.preferredPort)
            try await service.start()
            host = service
            startError = nil
            observeTask = Task { [weak self] in
                for await s in service.states { self?.state = s }
            }
            state = await service.currentState()
            refreshActivity()
            activityTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    self?.refreshActivity()
                }
            }
        } catch {
            startError = "Arrakis could not start: \(error.localizedDescription)"
        }
    }

    func stop() async {
        activityTask?.cancel()
        await host?.stop()
        observeTask?.cancel()
        host = nil
    }

    /// Host ID and pairing key, created on first launch.
    private func identity() throws -> (String, Data) {
        if let idData = try keychain.data("hostId"), let id = String(data: idData, encoding: .utf8),
           let psk = try keychain.data("psk"), psk.count == 32 {
            return (id, psk)
        }
        return try rotateIdentity()
    }

    @discardableResult
    private func rotateIdentity() throws -> (String, Data) {
        let id = UUID().uuidString
        let psk = try KeychainStore.randomKey()
        try keychain.set(Data(id.utf8), for: "hostId")
        try keychain.set(psk, for: "psk")
        return (id, psk)
    }

    // MARK: Pairing

    func showPairing() {
        do {
            let (id, psk) = try identity()
            let payload = PairingPayload(hostId: id, psk: psk, name: serviceName, host: Self.primaryIPv4(), port: state.port)
            let code = try payload.encodedString()
            pairingCode = code
            pairingQR = Self.qr(code)
            pairingExpiresAt = Date().addingTimeInterval(120)
            pairingHideTask?.cancel()
            pairingHideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(120))
                self?.hidePairing()
            }
        } catch {
            notice = "Cannot create pairing code: \(error.localizedDescription)"
        }
    }

    func hidePairing() {
        pairingCode = nil
        pairingQR = nil
        pairingExpiresAt = nil
        pairingHideTask?.cancel()
    }

    func copyPairingCode() {
        guard let pairingCode else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pairingCode, forType: .string)
        notice = "Pairing code copied. It contains the key; paste it only on your iPad."
    }

    /// Rotates the key: the paired iPad is disconnected and must scan a new code.
    func unpair() async {
        do {
            hidePairing()
            await stop()
            try rotateIdentity()
            await start()
            notice = "Unpaired. Scan a new pairing code on the iPad."
        } catch {
            notice = "Unpair failed: \(error.localizedDescription)"
        }
    }

    // MARK: Sending images (F09)

    func send(imageData: Data, message: String?, source: String) async {
        guard let host else { notice = "Arrakis is not running."; return }
        do {
            let m = try await host.enqueueImage(data: imageData, message: message,
                                                capture: CaptureInfo(capturedAt: Date(), source: source), project: nil)
            notice = state.connectedDevice == nil
                ? "Queued \(m.pixelWidth)×\(m.pixelHeight) image; it will arrive when the iPad connects."
                : "Sent \(m.pixelWidth)×\(m.pixelHeight) image to the iPad."
        } catch {
            notice = "Could not send image: \(error.localizedDescription)"
        }
    }

    // MARK: Misc

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            notice = "Launch at login: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func openStorage() { NSWorkspace.shared.open(storage.root) }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notice = "Copied."
    }

    var claudeCommand: String { "claude mcp add --scope user arrakis -- \"\(mcpPath)\"" }
    var codexConfig: String { "[mcp_servers.arrakis]\ncommand = \"\(mcpPath)\"" }

    /// Cheap file reads (two live manifests, the newest snapshot, the read log, two config files) every 2 s.
    func refreshActivity() {
        var a = Activity()
        let live = SnapshotStore.live(storage).list().first
        let done = SnapshotStore(storage: storage).list().first
        if let l = live, l.createdAt > (done?.createdAt ?? .distantPast) {
            a.canvas = l; a.canvasIsLive = true
            a.canvasURL = storage.live.appendingPathComponent(l.snapshotId.lowercased()).appendingPathComponent("composite.png")
        } else if let d = done {
            a.canvas = d
            a.canvasURL = storage.snapshots.appendingPathComponent(d.snapshotId.lowercased()).appendingPathComponent("composite.png")
        }
        a.lastReadAt = ReadLog(url: storage.readsLog).firstReads().values.max()
        let home = FileManager.default.homeDirectoryForCurrentUser
        func mentions(_ path: String, _ needle: String) -> Bool {
            (try? String(contentsOf: home.appendingPathComponent(path), encoding: .utf8))?.contains(needle) ?? false
        }
        a.claudeConnected = mentions(".claude.json", mcpPath)
        a.codexConnected = mentions(".codex/config.toml", "[mcp_servers.arrakis]")
        if a != activity {
            if a.canvas?.snapshotId != activity.canvas?.snapshotId { thumbnail = a.canvasURL.flatMap { NSImage(contentsOf: $0) } }
            activity = a
        }
    }

    /// Composite of `activity.canvas`, loaded once per canvas update.
    private(set) var thumbnail: NSImage?

    func openCanvas() {
        guard let url = activity.canvasURL else { return }
        if !NSWorkspace.shared.open(url) { notice = "Could not open \(url.lastPathComponent)." }
    }

    static func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }

    /// First non-loopback IPv4 on an active Wi-Fi/Ethernet interface, used as Bonjour fallback.
    static func primaryIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var candidates: [(String, String)] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  ifa.ifa_flags & UInt32(IFF_UP) != 0, ifa.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            candidates.append((String(cString: ifa.ifa_name), String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)))
        }
        return (candidates.first { $0.0.hasPrefix("en") } ?? candidates.first)?.1
    }
}
