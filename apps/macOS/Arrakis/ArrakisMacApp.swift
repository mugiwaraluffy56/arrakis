import AppKit
import ArrakisCore
import SwiftUI

@main
struct ArrakisMacApp: App {
    @State private var controller: HostController

    init() {
        let c = HostController()
        _controller = State(initialValue: c)
        // Start at launch, not when the menu first opens.
        Task { await c.start() }
    }

    var body: some Scene {
        // Same controls in a normal window: menu bar icons can be hidden behind the notch or by overflow.
        // Opens at launch and whenever Arrakis is opened again from Finder/Spotlight while running.
        Window("Arrakis", id: "main") {
            MenuContent(controller: controller)
                .frame(width: 360)
                .fixedSize(horizontal: false, vertical: true)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.presented)

        MenuBarExtra {
            MenuContent(controller: controller)
        } label: {
            Image(systemName: controller.state.connectedDevice == nil ? "pencil.and.scribble" : "ipad.and.arrow.forward")
                .accessibilityLabel(controller.state.connectedDevice == nil ? "Arrakis, iPad not connected" : "Arrakis, iPad connected")
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuContent: View {
    @Bindable var controller: HostController
    @State private var capture = WindowCapture()
    @State private var showSetup = false
    @State private var confirmUnpair = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let err = controller.startError {
                Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
            }
            Divider()
            pairing
            Divider()
            activity
            Divider()
            actions
            if showSetup { setup }
            if let notice = controller.notice {
                Text(notice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
    }

    private var header: some View {
        HStack {
            Text("Arrakis").font(.headline)
            Spacer()
            if let device = controller.state.connectedDevice {
                Label(device, systemImage: "circle.fill").labelStyle(StatusLabel(color: .green))
            } else if controller.state.listening {
                Label("Waiting for iPad", systemImage: "circle").labelStyle(StatusLabel(color: .secondary))
            } else {
                Label("Stopped", systemImage: "circle").labelStyle(StatusLabel(color: .red))
            }
        }
    }

    @ViewBuilder private var pairing: some View {
        if let qr = controller.pairingQR {
            VStack(alignment: .center, spacing: 8) {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 220, height: 220)
                    .accessibilityLabel("Pairing QR code")
                Text("Scan in Arrakis on the iPad: Settings → Scan pairing code. Hides in 2 minutes.")
                    .font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
                HStack {
                    Button("Copy code") { controller.copyPairingCode() }
                    Button("Hide") { controller.hidePairing() }
                }
            }
            .frame(maxWidth: .infinity)
        } else {
            HStack {
                Button("Pair iPad…") { controller.showPairing() }
                Spacer()
                Button("Unpair…", role: .destructive) { confirmUnpair = true }
                    .confirmationDialog("Unpair the iPad?", isPresented: $confirmUnpair) {
                        Button("Unpair and rotate key", role: .destructive) { Task { await controller.unpair() } }
                    } message: {
                        Text("The iPad is disconnected and must scan a new code. Sketches already on this Mac stay.")
                    }
            }
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let m = controller.state.lastSnapshot {
                HStack(alignment: .top, spacing: 8) {
                    if let img = controller.lastSnapshotThumbnail() {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(width: 72, height: 54)
                            .background(Color.white).clipShape(RoundedRectangle(cornerRadius: 4))
                            .accessibilityLabel("Latest sketch")
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Latest sketch").font(.caption).foregroundStyle(.secondary)
                        Text(m.createdAt, style: .relative).font(.callout) + Text(" ago").font(.callout)
                        if let note = m.note, !note.isEmpty { Text(note).font(.caption).lineLimit(2) }
                    }
                }
            } else {
                Text("No sketches yet. Draw on the iPad and tap Done.").font(.callout).foregroundStyle(.secondary)
            }
            if controller.state.pendingImages > 0 {
                Text("\(controller.state.pendingImages) image(s) waiting for the iPad").font(.caption)
            }
            if let err = controller.state.lastError {
                Text(err).font(.caption).foregroundStyle(.orange).lineLimit(3)
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button("Send image to iPad…") {
                guard let data = FilePick.chooseImage() else { return }
                Task { await controller.send(imageData: data, message: nil, source: "mac-file") }
            }
            Button("Capture window to iPad…") {
                Task {
                    do {
                        if let data = try await capture.pickAndCapture() {
                            await controller.send(imageData: data, message: nil, source: "mac-window")
                        }
                    } catch {
                        controller.notice = "Capture failed: \(error.localizedDescription). Use Send image instead."
                    }
                }
            }
            Button(showSetup ? "Hide agent setup" : "Agent setup…") { showSetup.toggle() }
        }
        .buttonStyle(.link)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !controller.mcpInstalled {
                Text("MCP server not installed. Run scripts/install.sh from the Arrakis repo.")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text("Claude Code").font(.caption.bold())
            CopyRow(text: controller.claudeCommand) { controller.copy($0) }
            Text("Codex (~/.codex/config.toml)").font(.caption.bold())
            CopyRow(text: controller.codexConfig) { controller.copy($0) }
            Text("Add --project <name> after the path to scope an agent to one project.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack {
            Toggle("Launch at login", isOn: Binding(get: { controller.launchAtLogin }, set: { controller.setLaunchAtLogin($0) }))
                .toggleStyle(.checkbox).font(.caption)
            Spacer()
            Button("Folder") { controller.openStorage() }.buttonStyle(.link).font(.caption)
            Button("Quit") {
                Task {
                    await controller.stop()
                    NSApp.terminate(nil)
                }
            }
            .keyboardShortcut("q")
        }
    }
}

private struct CopyRow: View {
    let text: String
    let copy: (String) -> Void

    var body: some View {
        HStack(alignment: .top) {
            Text(text).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { copy(text) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless).accessibilityLabel("Copy")
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.1)))
    }
}

private struct StatusLabel: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 7)).foregroundStyle(color)
            configuration.title.font(.caption)
        }
    }
}
