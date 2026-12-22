import ArrakisClient
import ArrakisCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum SidebarItem: Hashable {
    case canvas(String)
    case inbox
    case history
    case settings
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @State private var selection: SidebarItem?
    @State private var photoItem: PhotosPickerItem?
    @State private var importingFile = false

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    NavigationLink(value: SidebarItem.inbox) {
                        Label("Inbox", systemImage: "tray")
                            .badge(app.sync.unreadCount)
                    }
                    NavigationLink(value: SidebarItem.history) { Label("History", systemImage: "clock") }
                    NavigationLink(value: SidebarItem.settings) {
                        Label("Settings", systemImage: app.pairing == nil ? "exclamationmark.circle" : "gear")
                    }
                }
                Section("Canvases") {
                    ForEach(app.canvases) { c in
                        NavigationLink(value: SidebarItem.canvas(c.id)) {
                            Label(c.title, systemImage: c.base != nil ? "photo" : c.isStoryboard ? "film" : "scribble")
                        }
                        .contextMenu { Button("Delete", role: .destructive) { app.delete(c) } }
                    }
                }
            }
            .navigationTitle("Arrakis")
            .toolbar {
                Menu {
                    Button("New sketch", systemImage: "scribble") { select(app.newCanvas()) }
                    Button("New storyboard", systemImage: "film") { select(app.newCanvas(storyboard: true)) }
                    PhotosPicker(selection: $photoItem, matching: .images) { Label("Import photo", systemImage: "photo") }
                    Button("Import file", systemImage: "folder") { importingFile = true }
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("New canvas")
            }
        } detail: {
            switch selection {
            case .inbox: InboxView { selection = .canvas($0) }
            case .history: HistoryView()
            case .settings: SettingsView()
            case .canvas(let id):
                if let doc = app.canvases.first(where: { $0.id == id }) {
                    NavigationStack { CanvasScreen(doc: doc, store: app.canvasStore).id(doc.id) }
                } else {
                    ContentUnavailableView("Canvas not found", systemImage: "questionmark")
                }
            case nil:
                ContentUnavailableView("Pick a canvas", systemImage: "scribble", description: Text("Or tap + for a new sketch."))
            }
        }
        .onAppear { if selection == nil, let id = app.selectedCanvasId { selection = .canvas(id) } }
        .onChange(of: app.selectedCanvasId) { _, id in if let id { selection = .canvas(id) } }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { app.importImage(data) }
                else { app.alert = "That photo could not be loaded." }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.png, .jpeg]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do { app.importImage(try Data(contentsOf: url)) } catch { app.alert = error.localizedDescription }
            case .failure(let e):
                app.alert = e.localizedDescription
            }
        }
        .alert("Arrakis", isPresented: Binding(get: { app.alert != nil }, set: { if !$0 { app.alert = nil } })) {
            Button("OK") { app.alert = nil }
        } message: { Text(app.alert ?? "") }
    }

    private func select(_ doc: CanvasDocument) { selection = .canvas(doc.id) }
}

// MARK: Inbox

struct InboxView: View {
    @Environment(AppModel.self) private var app
    let open: (String) -> Void

    var body: some View {
        Group {
            if app.sync.inbox.isEmpty {
                ContentUnavailableView("No images yet", systemImage: "tray",
                                       description: Text("When an agent calls send_to_ipad, its image appears here."))
            } else {
                List(app.sync.inbox) { item in
                    Button {
                        app.openForReview(item)
                        if let id = app.selectedCanvasId { open(id) }
                    } label: { InboxRow(item: item) }
                    .disabled(!item.isDownloaded)
                }
            }
        }
        .navigationTitle("Inbox")
    }
}

struct InboxRow: View {
    @Environment(AppModel.self) private var app
    let item: InboxItem

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(url: item.isDownloaded ? try? app.link.store.inboxImageURL(item) : nil)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.manifest.message ?? "Image from agent").font(.headline).lineLimit(2)
                HStack(spacing: 6) {
                    Text(item.manifest.createdAt, style: .relative) + Text(" ago")
                    Text("· \(item.manifest.pixelWidth)×\(item.manifest.pixelHeight)")
                    if let p = item.manifest.project { Text("· \(p)") }
                }
                .font(.caption).foregroundStyle(.secondary)
                if !item.isDownloaded { Text("Downloading…").font(.caption) }
                else if item.openedAt == nil { Text("Tap to annotate").font(.caption).foregroundStyle(.tint) }
            }
            Spacer()
            if item.openedAt == nil {
                Circle().fill(.tint).frame(width: 10, height: 10).accessibilityLabel("Unread")
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct Thumbnail: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.white)
            if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit) }
            else { Image(systemName: "photo").foregroundStyle(.secondary) }
        }
        .frame(width: 96, height: 72)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
        .task(id: url) {
            guard let url else { image = nil; return }
            image = await Task.detached(priority: .utility) {
                guard let data = try? Data(contentsOf: url), let t = try? ImageTools.thumbnail(data, maxPixel: 240) else { return nil as UIImage? }
                return UIImage(data: t)
            }.value
        }
        .accessibilityHidden(true)
    }
}

// MARK: History

struct HistoryView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if app.sync.history.isEmpty {
                ContentUnavailableView("Nothing sent yet", systemImage: "clock", description: Text("Tap Done on a canvas to send a sketch."))
            } else {
                List(app.sync.history) { item in
                    NavigationLink { HistoryDetail(item: item) } label: {
                        HStack(spacing: 12) {
                            Thumbnail(url: try? app.link.store.snapshotFileURL(item.id, name: "composite.png"))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.manifest.note ?? (item.manifest.base != nil ? "Annotated screenshot" : "Sketch")).lineLimit(2)
                                Text(item.manifest.createdAt, format: .dateTime.month().day().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            StatusBadge(status: item.status)
                        }
                    }
                }
            }
        }
        .navigationTitle("History")
    }
}

struct StatusBadge: View {
    let status: HistoryItem.Status
    var body: some View {
        let (text, color): (String, Color) = switch status {
        case .pending: ("Saved on iPad", .orange)
        case .onMac: ("On Mac", .blue)
        case .seen: ("Seen by agent", .green)
        }
        Text(text).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.15))).foregroundStyle(color)
    }
}

/// Before/after for a review cycle: original screenshot, the user's annotation, and the agent's next image.
struct HistoryDetail: View {
    @Environment(AppModel.self) private var app
    let item: HistoryItem
    @State private var showOriginal = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if item.manifest.files["original.png"] != nil {
                    Picker("Show", selection: $showOriginal) {
                        Text("Annotated").tag(false)
                        Text("Original").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                FullImage(url: try? app.link.store.snapshotFileURL(item.id, name: showOriginal ? "original.png" : "composite.png"))
                if let note = item.manifest.note { Text(note) }
                if let voice = item.manifest.voiceNote { Text("Voice: \(voice)").foregroundStyle(.secondary) }
                if let next = nextAgentImage {
                    Text("Agent's next image").font(.headline)
                    FullImage(url: try? app.link.store.inboxImageURL(next))
                    if let m = next.manifest.message { Text(m).foregroundStyle(.secondary) }
                }
            }
            .padding()
        }
        .navigationTitle(item.manifest.createdAt.formatted(.dateTime.hour().minute()))
    }

    /// First agent image that arrived after this snapshot (same project).
    private var nextAgentImage: InboxItem? {
        app.sync.inbox.filter { $0.isDownloaded && $0.manifest.createdAt > item.manifest.createdAt && $0.manifest.project == item.manifest.project }
            .min { $0.manifest.createdAt < $1.manifest.createdAt }
    }
}

struct FullImage: View {
    let url: URL?
    var body: some View {
        if let url, let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
            Image(uiImage: img).resizable().aspectRatio(contentMode: .fit)
                .background(Color.white).clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Image")
        } else {
            ContentUnavailableView("Image unavailable", systemImage: "photo")
        }
    }
}

// MARK: Settings

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @State private var scanning = false
    @State private var pasted = ""
    @State private var confirmClear: String?
    @State private var exportURL: URL?

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: app.connectionText)
                if let p = app.pairing {
                    LabeledContent("Mac", value: p.name.isEmpty ? (p.host ?? "Mac") : p.name)
                    Button("Forget this Mac", role: .destructive) { Task { await app.forgetMac() } }
                } else {
                    Button("Scan pairing code") { scanning = true }
                    TextField("…or paste the code from the Mac", text: $pasted)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Pair with pasted code") { Task { if await app.pair(with: pasted) { pasted = "" } } }
                        .disabled(pasted.isEmpty)
                }
            } header: { Text("Mac") } footer: {
                Text("On the Mac: Arrakis menu bar → Pair iPad…. If the iPad can't find the Mac, allow Local Network for Arrakis in Settings → Privacy & Security.")
            }
            Section("Drawing") {
                Toggle("Draw with finger", isOn: $fingerDrawing)
                Text(fingerDrawing ? "Pan and zoom with two fingers." : "Apple Pencil draws; one finger pans.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Storage") {
                LabeledContent("Pending sends", value: "\(app.sync.pendingCount)")
                LabeledContent("Used", value: ByteCountFormatter.string(fromByteCount: Int64(app.link.store.byteCount()), countStyle: .file))
                Button("Export history") { exportURL = exportHistory() }
                Button("Clear history…", role: .destructive) { confirmClear = "history" }
                Button("Clear inbox…", role: .destructive) { confirmClear = "inbox" }
            }
            Section("Diagnostics") {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                if let e = app.sync.lastError { Text(e).font(.caption).foregroundStyle(.orange) }
            }
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $scanning) {
            PairingScanner { code in
                scanning = false
                Task { _ = await app.pair(with: code) }
            }
        }
        .sheet(item: Binding(get: { exportURL.map(ExportItem.init) }, set: { exportURL = $0?.url })) { item in
            ShareSheet(items: [item.url])
        }
        .confirmationDialog("Delete permanently?", isPresented: Binding(get: { confirmClear != nil }, set: { if !$0 { confirmClear = nil } })) {
            Button("Delete", role: .destructive) {
                Task {
                    do {
                        if confirmClear == "history" { try await app.link.clearHistory() } else { try await app.link.clearInbox() }
                    } catch { app.alert = error.localizedDescription }
                    confirmClear = nil
                }
            }
        } message: {
            Text(confirmClear == "history" ? "Sent sketches are removed from this iPad. Pending sends and copies on the Mac stay."
                                           : "Images from agents are removed from this iPad.")
        }
    }

    /// Copies sent and pending snapshots into a dated folder for the share sheet (Save to Files).
    private func exportHistory() -> URL? {
        let fm = FileManager.default
        let dest = fm.temporaryDirectory.appendingPathComponent("Arrakis export \(Date().formatted(.iso8601.year().month().day()))")
        do {
            try? fm.removeItem(at: dest)
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            for item in app.sync.history {
                let dir = dest.appendingPathComponent(item.id)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try ArrakisJSON.encoder().encode(item.manifest).write(to: dir.appendingPathComponent("manifest.json"))
                for name in item.manifest.files.keys {
                    try fm.copyItem(at: try app.link.store.snapshotFileURL(item.id, name: name), to: dir.appendingPathComponent(name))
                }
            }
            return dest
        } catch {
            app.alert = "Export failed: \(error.localizedDescription)"
            return nil
        }
    }
}

struct ExportItem: Identifiable { let url: URL; var id: URL { url } }

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
