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
    var notice: String?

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
        } catch {
            startError = "Arrakis could not start: \(error.localizedDescription)"
        }
    }

    func stop() async {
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

    func lastSnapshotThumbnail() -> NSImage? {
        guard let m = state.lastSnapshot,
              let data = try? SnapshotStore(storage: storage).fileData(m.snapshotId, name: "composite.png") else { return nil }
        return NSImage(data: data)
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
