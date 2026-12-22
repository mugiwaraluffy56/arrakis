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
                .fixedSize(horizontal: false, vertical: true)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.presented)

        MenuBarExtra {
            MenuContent(controller: controller)
        } label: {
            Image(controller.state.connectedDevice == nil ? "MenuBarIconIdle" : "MenuBarIcon")
                .accessibilityLabel(controller.state.connectedDevice == nil ? "Arrakis, iPad not connected" : "Arrakis, iPad connected")
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuContent: View {
    @Bindable var controller: HostController
    @State private var capture = WindowCapture()
    @State private var confirmUnpair = false
    @State private var showSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let err = controller.startError {
                Callout(text: err, symbol: "exclamationmark.triangle.fill", tint: .red)
            }
            canvasCard
            sendButtons
            PanelSection("iPad") { pairing }
            PanelSection("Agents") { agents }
            if let notice = controller.notice {
                Text(notice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 360)
        .animation(.easeOut(duration: 0.15), value: controller.notice)
        .animation(.easeOut(duration: 0.15), value: controller.pairingQR != nil)
        .onAppear { controller.refreshActivity() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Image("ArrakisMark").resizable().aspectRatio(contentMode: .fit).frame(width: 26, height: 25)
                .accessibilityHidden(true)
            Text("Arrakis").font(.title3.weight(.semibold))
            Spacer()
            statusPill
        }
    }

    private var statusPill: some View {
        let (color, text): (Color, String) = if let device = controller.state.connectedDevice {
            (.green, controller.activity.canvasIsLive && isRecent(controller.activity.canvas?.createdAt) ? "\(device) · Live" : device)
        } else if controller.state.listening {
            (.secondary, "Waiting for iPad")
        } else {
            (.red, "Stopped")
        }
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(Capsule().fill(.quaternary.opacity(0.6)))
        .accessibilityElement(children: .combine)
    }

    private func isRecent(_ date: Date?) -> Bool { date.map { Date().timeIntervalSince($0) < 120 } ?? false }

    // MARK: Canvas

    @ViewBuilder private var canvasCard: some View {
        let a = controller.activity
        VStack(alignment: .leading, spacing: 0) {
            Button { controller.openCanvas() } label: {
                ZStack {
                    Rectangle().fill(Color(nsColor: .textBackgroundColor))
                    if let img = controller.thumbnail {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).padding(6)
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: "pencil.and.scribble").font(.title2)
                            Text("Draw on the iPad; your agent sees it live.").font(.callout)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 170)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(a.canvasURL == nil)
            .help("Open in Preview")
            .accessibilityLabel(a.canvas == nil ? "No sketch yet" : "Latest canvas. Opens in Preview")

            Divider()
            VStack(alignment: .leading, spacing: 3) {
                if let m = a.canvas {
                    HStack(spacing: 4) {
                        Text(a.canvasIsLive ? "Live canvas" : "Saved with Done").font(.callout.weight(.medium))
                        Text("·").foregroundStyle(.tertiary)
                        Text(m.createdAt, format: .relative(presentation: .named)).font(.callout).foregroundStyle(.secondary)
                    }
                    if let note = m.note, !note.isEmpty {
                        Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                } else {
                    Text("No sketches yet").font(.callout.weight(.medium))
                }
                Group {
                    if let read = a.lastReadAt {
                        Text("Agent last looked ") + Text(read, format: .relative(presentation: .named))
                    } else {
                        Text("No agent has looked yet")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if controller.state.pendingImages > 0 {
                    Label("\(controller.state.pendingImages) image\(controller.state.pendingImages == 1 ? "" : "s") waiting for the iPad",
                          systemImage: "clock").font(.caption).foregroundStyle(.secondary)
                }
                if let err = controller.state.lastError {
                    Text(err).font(.caption).foregroundStyle(.orange).lineLimit(3)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.35)))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private var sendButtons: some View {
        HStack(spacing: 8) {
            Button {
                guard let data = FilePick.chooseImage() else { return }
                Task { await controller.send(imageData: data, message: nil, source: "mac-file") }
            } label: {
                Label("Send Image…", systemImage: "photo").frame(maxWidth: .infinity)
            }
            Button {
                Task {
                    do {
                        if let data = try await capture.pickAndCapture() {
                            await controller.send(imageData: data, message: nil, source: "mac-window")
                        }
                    } catch {
                        controller.notice = "Capture failed: \(error.localizedDescription). Use Send Image instead."
                    }
                }
            } label: {
                Label("Capture Window…", systemImage: "macwindow").frame(maxWidth: .infinity)
            }
        }
        .controlSize(.large)
        .help("Opens on the iPad as a new canvas to draw on")
    }

    // MARK: iPad

    @ViewBuilder private var pairing: some View {
        if let qr = controller.pairingQR {
            VStack(spacing: 10) {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 200, height: 200)
                    .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(.white))
                    .accessibilityLabel("Pairing QR code")
                Text("On the iPad: Arrakis → Settings → Scan pairing code. Hides in 2 minutes.")
                    .font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
                HStack {
                    Button("Copy Code") { controller.copyPairingCode() }
                    Button("Done") { controller.hidePairing() }.keyboardShortcut(.cancelAction)
                }
            }
            .frame(maxWidth: .infinity)
        } else {
            HStack {
                Text(controller.state.connectedDevice.map { "Connected to \($0)" } ?? "Not connected")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(controller.state.connectedDevice == nil ? "Pair iPad…" : "Pair Again…") { controller.showPairing() }
                Menu {
                    Button("Unpair and Rotate Key…", role: .destructive) { confirmUnpair = true }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("More pairing options")
            }
            .confirmationDialog("Unpair the iPad?", isPresented: $confirmUnpair) {
                Button("Unpair and Rotate Key", role: .destructive) { Task { await controller.unpair() } }
            } message: {
                Text("The iPad is disconnected and must scan a new code. Sketches already on this Mac stay.")
            }
        }
    }

    // MARK: Agents

    @ViewBuilder private var agents: some View {
        if !controller.mcpInstalled {
            Callout(text: "MCP server not installed. Run scripts/install.sh from the Arrakis repo.",
                    symbol: "exclamationmark.triangle.fill", tint: .orange)
        }
        AgentRow(name: "Claude Code", connected: controller.activity.claudeConnected,
                 copyTitle: "Copy Command", text: controller.claudeCommand) { controller.copy($0) }
        AgentRow(name: "Codex", connected: controller.activity.codexConnected,
                 copyTitle: "Copy Config", text: controller.codexConfig) { controller.copy($0) }
        DisclosureGroup("Setup details", isExpanded: $showSetup) {
            VStack(alignment: .leading, spacing: 6) {
                CopyRow(text: controller.claudeCommand) { controller.copy($0) }
                CopyRow(text: controller.codexConfig) { controller.copy($0) }
                Text("Add --project <name> after the path to scope an agent to one project.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
        }
        .font(.caption)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Toggle("Open at login", isOn: Binding(get: { controller.launchAtLogin }, set: { controller.setLaunchAtLogin($0) }))
                .toggleStyle(.checkbox).font(.callout)
            Spacer()
            Button { controller.openStorage() } label: { Image(systemName: "folder") }
                .buttonStyle(.borderless).help("Open the Arrakis folder").accessibilityLabel("Open the Arrakis folder")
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

private struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content
        }
    }
}

private struct AgentRow: View {
    let name: String
    let connected: Bool
    let copyTitle: String
    let text: String
    let copy: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: connected ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(connected ? Color.green : Color.secondary)
            Text(name).font(.callout)
            Spacer()
            if connected {
                Text("Connected").font(.callout).foregroundStyle(.secondary)
            } else {
                Button(copyTitle) { copy(text) }.controlSize(.small)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), \(connected ? "connected" : "not set up")")
    }
}

private struct Callout: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.1)))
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
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
    }
}
