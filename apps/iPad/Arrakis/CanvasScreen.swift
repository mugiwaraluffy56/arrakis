import ArrakisClient
import ArrakisCore
import PencilKit
import SwiftUI

/// Actions owned by the root view (sheets, pickers) that the canvas chrome triggers.
struct RootActions {
    var show: (RootSheet) -> Void
    var importPhoto: () -> Void
    var importFile: () -> Void
}

enum RootSheet: String, Identifiable {
    case inbox, history, settings
    var id: String { rawValue }
}

/// Full-screen canvas: top bar, floating undo/zoom pills, tool rail and the note bar over an infinite dot grid.
struct CanvasScreen: View {
    @Environment(AppModel.self) private var app
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @Environment(\.colorScheme) private var colorScheme
    @State var doc: CanvasDocument
    @State private var drawing: PKDrawing
    @State private var baseImage: UIImage?
    @State private var showDone = false
    @State private var showItems = false
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var confirmDelete = false
    @State private var showConnection = false
    @State private var showWidth = false
    @State private var controller = CanvasController()
    @State private var saveTask: Task<Void, Never>?
    @State private var liveTask: Task<Void, Never>?
    @State private var lastLivePush = Date.distantPast
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?
    /// Content moved by growth while opening; the agent's marks are moved to match once the view appears.
    @State private var openShift: (dx: Double, dy: Double)?
    let actions: RootActions

    init(doc: CanvasDocument, store: CanvasStore, actions: RootActions) {
        var doc = doc
        var openShift: (dx: Double, dy: Double)?
        // Canvases made before the infinite canvas (or with content near an edge) get room on every side.
        var drawing = store.loadDrawing(doc.id)
        if let g = doc.growth(inkBounds: drawing.strokes.isEmpty ? nil : drawing.bounds) {
            doc.shift(dx: g.dx, dy: g.dy)
            doc.size = g.size
            if g.dx != 0 || g.dy != 0 {
                drawing = drawing.transformed(using: CGAffineTransform(translationX: g.dx, y: g.dy))
                openShift = (g.dx, g.dy)
            }
        }
        _openShift = State(initialValue: openShift)
        _doc = State(initialValue: doc)
        _drawing = State(initialValue: drawing)
        _baseImage = State(initialValue: store.baseImageData(doc).flatMap(UIImage.init(data:)))
        self.actions = actions
    }

    var body: some View {
        // No top bar: the canvas runs edge to edge and every control floats.
        ZStack {
            CanvasHostView(doc: $doc, initialDrawing: drawing, baseImage: baseImage, fingerDrawing: fingerDrawing,
                           onDrawingChanged: drawingChanged, controller: controller,
                           agentLayer: app.hiddenAgentLayers.contains(doc.id) ? nil : app.agentLayer(doc.id),
                           colorScheme: colorScheme)
                .ignoresSafeArea()
            overlays
        }
        .background(Theme.paper.ignoresSafeArea())
        .onAppear {
            controller.mutate = { change in
                change(&doc)
                doc.updatedAt = Date()
            }
            controller.contentRect = {
                let empty = drawing.strokes.isEmpty && doc.shapes.isEmpty && doc.frames.isEmpty && doc.base == nil
                return empty ? nil : Renderer.cg(Renderer.contentRect(doc, drawing: drawing))
            }
        }
        .onChange(of: doc) { _, _ in scheduleSave() }
        .onChange(of: doc.liveContent) { _, _ in scheduleLive() }
        .onChange(of: doc.offset) { _, _ in scheduleLive() } // the agent's "viewport" view follows panning and zoom
        .onChange(of: app.status(of: doc.lastSnapshotId)) { _, s in if let s { show(statusText(s)) } }
        .onChange(of: app.sync.agentLayers[doc.id]?.layerId) { _, _ in
            // New marks from the agent: make sure they are visible.
            guard app.agentLayer(doc.id) != nil else { return }
            app.hiddenAgentLayers.remove(doc.id)
            show("Your agent marked this canvas")
        }
        .task {
            if let s = openShift {
                openShift = nil
                await app.shiftAgentLayer(doc.id, dx: s.dx, dy: s.dy)
            }
        }
        .task { app.pushLive(doc, drawing: drawing, viewport: controller.visibleRect()) } // the open canvas is what the agent sees
        .onDisappear { flushSave() }
        .sheet(isPresented: $showDone) {
            DoneSheet(doc: doc, drawing: drawing, viewport: controller.visibleRect()) { updated in
                if let updated { doc = updated }
                showDone = false
            }
        }
        .sheet(isPresented: $showItems) { ItemsSheet(doc: $doc, controller: controller) }
        .alert("Rename canvas", isPresented: $renaming) {
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let t = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { doc.title = String(t.prefix(60)) }
            }
        }
        .confirmationDialog("Delete \(doc.title)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete canvas", role: .destructive) { app.delete(doc) }
        } message: { Text("The ink and notes on this canvas are removed from the iPad. Sketches already sent stay in History.") }
    }

    // MARK: Top bar

    /// Everything the old top bar held, in one menu behind the Arrakis mark (bottom-left).
    private var homeMenu: some View {
        Menu {
            Section(doc.title) {
                Button("Rename…", systemImage: "pencil") { newTitle = doc.title; renaming = true }
                Button(doc.isStoryboard ? "Storyboard steps…" : "Frames & storyboard…", systemImage: "rectangle.split.3x1") {
                    showItems = true
                }
                Button("Delete canvas…", systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
            Section("Canvases") {
                ForEach(app.canvases) { c in
                    Button { open(c.id) } label: {
                        if c.id == doc.id { Label(c.title, systemImage: "checkmark") } else { Text(c.title) }
                    }
                }
            }
            Section {
                Button("New sketch", systemImage: "scribble") { flushSave(); app.newCanvas() }
                Button("New storyboard", systemImage: "film") { flushSave(); app.newCanvas(storyboard: true) }
                Button("Import photo", systemImage: "photo") { actions.importPhoto() }
                Button("Import file", systemImage: "folder") { actions.importFile() }
            }
            Section {
                Button(app.sync.unreadCount > 0 ? "Inbox (\(app.sync.unreadCount) new)" : "Inbox", systemImage: "tray") {
                    actions.show(.inbox)
                }
                Button("History", systemImage: "clock") { actions.show(.history) }
                Button("Settings", systemImage: "gearshape") { actions.show(.settings) }
            }
        } label: {
            ArrakisMark().frame(width: 24, height: 23)
                .frame(width: 44, height: 44)
                .overlay(alignment: .topTrailing) {
                    if app.sync.unreadCount > 0 {
                        Circle().fill(Theme.accent).frame(width: 8, height: 8).offset(x: -6, y: 7)
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityLabel(app.sync.unreadCount > 0 ? "Menu, \(app.sync.unreadCount) unread in Inbox" : "Menu")
        .accessibilityHint("Canvases, inbox, history and settings. Current canvas: \(doc.title)")
    }

    private var connectionChip: some View {
        let (dot, text): (Color, String) = switch app.sync.connection {
        case .connected: (Theme.live, app.isLive ? "Live" : "Connected")
        case .connecting: (Color(white: 0.65), "Connecting")
        case .offline: (Color(white: 0.65), "Offline")
        case .unpaired: (Theme.accent, "Not paired")
        }
        return Button { showConnection = true } label: {
            HStack(spacing: 6) {
                Circle().fill(dot).frame(width: 7, height: 7)
                Text(text).font(Theme.font(13)).foregroundStyle(Theme.secondaryInk)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showConnection, arrowEdge: .bottom) {
            ConnectionDetails(doc: doc) {
                showConnection = false
                actions.show(.settings)
            }
        }
        .accessibilityLabel(app.isLive ? "\(app.connectionText). Live: your agent sees this canvas" : app.connectionText)
        .accessibilityHint("Shows connection details")
    }

    // MARK: Floating controls

    /// Only two floating pieces: the tool rail on the left and the note bar (with a small zoom chip) at the bottom.
    private var overlays: some View {
        ZStack {
            HStack {
                toolRail
                Spacer()
            }
            .padding(.leading, 20)

            if let layer = app.agentLayer(doc.id) {
                VStack {
                    agentCard(layer)
                    Spacer()
                }
                .padding(.top, 16)
                .padding(.horizontal, 160) // hugs short messages, wraps long ones clear of the corners
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            VStack(spacing: 12) {
                Spacer()
                if let toast {
                    Text(toast).font(Theme.font(14)).foregroundStyle(Theme.paper)
                        .padding(.horizontal, 15).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.ink))
                        .transition(.opacity)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                HStack(alignment: .center, spacing: 12) {
                    HStack(spacing: 0) {
                        homeMenu
                        connectionChip
                    }
                    .floatingCard()
                    Spacer(minLength: 0)
                    zoomChip
                    doneButton
                }
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 20)
            .animation(.easeOut(duration: 0.2), value: toast)
        }
        .background(shortcuts)
    }

    /// The agent's marks on this canvas: what it said, show/hide, remove.
    private func agentCard(_ layer: AgentLayer) -> some View {
        let hidden = app.hiddenAgentLayers.contains(doc.id)
        return HStack(spacing: 8) {
            Circle().fill(Color(uiColor: AgentLayerView.agentColor)).frame(width: 8, height: 8).padding(.leading, 10)
            Text(layer.message ?? "Agent marks · \(layer.marks.count)")
                .font(Theme.font(13)).foregroundStyle(hidden ? Theme.secondaryInk : Theme.ink)
                .lineLimit(2)
            Button {
                if hidden { app.hiddenAgentLayers.remove(doc.id) } else { app.hiddenAgentLayers.insert(doc.id) }
            } label: { Image(systemName: hidden ? "eye.slash" : "eye") }
                .buttonStyle(IconButtonStyle(size: 15))
                .accessibilityLabel(hidden ? "Show agent marks" : "Hide agent marks")
            Button { Task { await app.clearAgentLayer(doc.id) } } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle(size: 15))
                .accessibilityLabel("Remove agent marks")
        }
        .floatingCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent marks: \(layer.message ?? "\(layer.marks.count) marks")")
    }

    /// Keyboard shortcuts for actions that have no always-visible button.
    private var shortcuts: some View {
        Group {
            Button("Zoom in") { controller.zoom(by: 1.25) }.keyboardShortcut("=", modifiers: .command)
            Button("Zoom out") { controller.zoom(by: 1 / 1.25) }.keyboardShortcut("-", modifiers: .command)
            Button("Zoom to fit") { controller.zoomToFit() }.keyboardShortcut("0", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    /// Pinch to zoom; tap the chip to fit, hold it for steps.
    private var zoomChip: some View {
        Menu {
            Button("Zoom in", systemImage: "plus.magnifyingglass") { controller.zoom(by: 1.25) }
            Button("Zoom out", systemImage: "minus.magnifyingglass") { controller.zoom(by: 1 / 1.25) }
            Button("Actual size", systemImage: "1.magnifyingglass") { controller.zoom(by: 1 / max(controller.zoomScale, 0.01)) }
        } label: {
            Text("\(Int((controller.zoomScale * 100).rounded()))%").font(Theme.font(13)).monospacedDigit()
                .foregroundStyle(Theme.secondaryInk)
                .frame(minWidth: 52, minHeight: 36)
        } primaryAction: {
            controller.zoomToFit()
        }
        .floatingCard(radius: 12)
        .accessibilityLabel("Zoom \(Int((controller.zoomScale * 100).rounded())) percent")
        .accessibilityHint("Tap to fit. Hold for zoom steps.")
    }

    private var toolRail: some View {
        VStack(spacing: 2) {
            Button { controller.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .keyboardShortcut("z", modifiers: .command).accessibilityLabel("Undo")
                .disabled(!controller.canUndo)
            Button { controller.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift]).accessibilityLabel("Redo")
                .disabled(!controller.canRedo)
            Rectangle().fill(Theme.border).frame(width: 28, height: 1).padding(.vertical, 5)
            ForEach(DrawTool.allCases) { t in
                Button { controller.select(t) } label: { Image(systemName: t.symbol) }
                    .buttonStyle(IconButtonStyle(size: 20, active: controller.tool == t))
                    .accessibilityLabel(t.title)
                    .accessibilityAddTraits(controller.tool == t ? .isSelected : [])
            }
            Rectangle().fill(Theme.border).frame(width: 28, height: 1).padding(.vertical, 5)
            // The system color picker: grid, spectrum, sliders, eyedropper and saved colors.
            ColorPicker("Ink color", selection: Binding(get: { Color(uiColor: controller.color) },
                                                        set: { controller.color = UIColor($0) }), supportsOpacity: true)
                .labelsHidden()
                .frame(width: 44, height: 44)
            Button { showWidth = true } label: {
                let w = controller.inkTool == .marker ? controller.markerWidth : controller.pencilWidth
                Circle().fill(Theme.ink).frame(width: min(4 + w * 0.6, 22), height: min(4 + w * 0.6, 22))
            }
            .buttonStyle(IconButtonStyle())
            .popover(isPresented: $showWidth, arrowEdge: .leading) { WidthPicker(controller: controller) }
            .accessibilityLabel("Stroke width")
        }
        .buttonStyle(IconButtonStyle(size: 18))
        .padding(3)
        .floatingCard()
    }

    private var doneButton: some View {
        Button {
            flushSave()
            showDone = true
        } label: {
            HStack(spacing: 6) {
                Text("Done")
                Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold))
            }
        }
        .buttonStyle(PrimaryButtonStyle())
        .shadow(color: Theme.shadow.opacity(0.08), radius: 9, y: 4)
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityHint("Preview and send this sketch to your Mac")
    }

    // MARK: Behavior

    private func drawingChanged(_ d: PKDrawing) {
        drawing = d
        if let g = doc.growth(inkBounds: d.strokes.isEmpty ? nil : d.bounds) {
            controller.grow(dx: g.dx, dy: g.dy, to: g.size)
            if g.dx != 0 || g.dy != 0 { Task { await app.shiftAgentLayer(doc.id, dx: g.dx, dy: g.dy) } }
        }
        scheduleSave()
        scheduleLive()
    }

    private func open(_ id: String) {
        guard id != doc.id else { return }
        flushSave()
        app.selectedCanvasId = id
    }

    private func show(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    private func statusText(_ s: HistoryItem.Status) -> String {
        switch s {
        case .pending:
            app.sync.uploading == doc.lastSnapshotId ? "Sending…"
                : app.isConnected ? "Saved on iPad" : "Saved on iPad. Will send when the Mac reconnects."
        case .onMac: "On Mac"
        case .seen: "Seen by agent"
        }
    }

    /// Streams the canvas after a short pause in drawing, and at least every 1.5 s while drawing continues.
    private func scheduleLive() {
        let overdue = Date().timeIntervalSince(lastLivePush) >= 1.5
        liveTask?.cancel()
        liveTask = Task {
            if !overdue {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
            }
            lastLivePush = Date()
            app.pushLive(doc, drawing: drawing, viewport: controller.visibleRect())
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            flushSave()
        }
    }

    private func flushSave() {
        saveTask?.cancel()
        // Deleted while open: saving now would resurrect it.
        guard app.canvases.contains(where: { $0.id == doc.id }) else { return }
        do {
            try app.canvasStore.saveDrawing(drawing, id: doc.id)
            var d = doc
            d.updatedAt = Date()
            app.persist(d)
        } catch {
            app.alert = "Autosave failed: \(error.localizedDescription)"
        }
    }
}

/// Stroke width for the current ink tool: presets plus a fine slider, with a live preview in the ink color.
struct WidthPicker: View {
    @Bindable var controller: CanvasController

    var body: some View {
        let marker = controller.inkTool == .marker
        let type: PKInkingTool.InkType = marker ? .marker : .pen
        let range = type.validWidthRange
        let presets: [CGFloat] = marker ? [6, 10, 16, 24, 32] : [1, 2, 3, 5, 8, 12, 18]
        let width = Binding(get: { marker ? controller.markerWidth : controller.pencilWidth },
                            set: { if marker { controller.markerWidth = $0 } else { controller.pencilWidth = $0 } })
        VStack(alignment: .leading, spacing: 14) {
            Text(marker ? "Marker width" : "Pencil width").font(Theme.font(15, bold: true))
            Capsule().fill(Theme.displayed(controller.color).opacity(marker ? 0.45 : 1))
                .frame(width: 200, height: max(1, min(width.wrappedValue, 40)))
                .frame(height: 44)
                .accessibilityHidden(true)
            HStack(spacing: 4) {
                ForEach(presets.filter { range.contains($0) }, id: \.self) { p in
                    Button { width.wrappedValue = p } label: {
                        Circle().fill(Theme.ink).frame(width: min(3 + p * 0.55, 20), height: min(3 + p * 0.55, 20))
                    }
                    .buttonStyle(IconButtonStyle(active: abs(width.wrappedValue - p) < 0.25))
                    .accessibilityLabel("\(Int(p)) points")
                }
            }
            HStack {
                Slider(value: width, in: range.lowerBound...range.upperBound)
                    .accessibilityLabel("Width")
                Text(String(format: "%.1f", width.wrappedValue)).font(Theme.font(13)).monospacedDigit()
                    .foregroundStyle(Theme.secondaryInk).frame(width: 36, alignment: .trailing)
            }
        }
        .padding(18)
        .frame(width: 300)
        .tint(Theme.ink)
        .presentationCompactAdaptation(.popover)
    }
}

/// What the connection chip opens: which Mac, whether the agent sees this canvas live, and what is queued.
struct ConnectionDetails: View {
    @Environment(AppModel.self) private var app
    let doc: CanvasDocument
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "laptopcomputer").font(.system(size: 22)).foregroundStyle(Theme.secondaryInk)
                VStack(alignment: .leading, spacing: 2) {
                    Text(macName).font(Theme.font(16, bold: true))
                    Text(app.connectionText).font(Theme.font(13)).foregroundStyle(Theme.secondaryInk)
                }
            }
            Rectangle().fill(Theme.border).frame(height: 1)
            row("Live canvas") {
                if app.isLive, let t = app.sync.liveSyncedAt {
                    HStack(spacing: 4) {
                        Circle().fill(Theme.live).frame(width: 7, height: 7)
                        Text("Agent sees this canvas · ") + Text(t, style: .relative) + Text(" ago")
                    }
                } else {
                    Text(app.isConnected ? "Waiting for the next stroke" : "Off while the Mac is away")
                }
            }
            if let s = app.status(of: doc.lastSnapshotId) {
                row("Last sent") { Text(s == .seen ? "Seen by agent" : s == .onMac ? "On Mac" : "Saved on iPad") }
            }
            row("Waiting to send") { Text(app.sync.pendingCount == 0 ? "Nothing" : "\(app.sync.pendingCount)") }
            if let p = doc.project ?? app.sync.projects.first { row("Project") { Text(p) } }
            if let e = app.sync.lastError {
                Text(e).font(Theme.font(13)).foregroundStyle(Theme.accentStrong).fixedSize(horizontal: false, vertical: true)
            }
            Button(app.pairing == nil ? "Pair a Mac…" : "Pairing & settings…", action: openSettings)
                .font(Theme.font(15, bold: true))
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.hover))
        }
        .padding(18)
        .frame(width: 320)
        .presentationCompactAdaptation(.popover)
    }

    private var macName: String {
        guard let p = app.pairing else { return "No Mac paired" }
        return p.name.isEmpty ? (p.host ?? "Mac") : p.name
    }

    private func row<V: View>(_ label: String, @ViewBuilder value: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Theme.secondaryInk)
            Spacer(minLength: 12)
            value().multilineTextAlignment(.trailing)
        }
        .font(Theme.font(14))
    }
}

/// Preview of the exact image the agent will see, plus note, scope and project.
struct DoneSheet: View {
    @Environment(AppModel.self) private var app
    let doc: CanvasDocument
    let drawing: PKDrawing
    let viewport: Rect?
    let finish: (CanvasDocument?) -> Void

    @State private var note: String
    @State private var frameId: String?
    @State private var project: String?
    @State private var preview: AppModel.DonePreview?
    @State private var sending = false
    /// Matches the Mac's manifest validation for note length.
    static let maxText = 10_000

    init(doc: CanvasDocument, drawing: PKDrawing, viewport: Rect?, finish: @escaping (CanvasDocument?) -> Void) {
        self.doc = doc
        self.drawing = drawing
        self.viewport = viewport
        self.finish = finish
        _note = State(initialValue: doc.note)
        _project = State(initialValue: doc.project)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("The agent will see") {
                    if let p = preview, let img = UIImage(data: p.png) {
                        Image(uiImage: img).resizable().aspectRatio(contentMode: .fit).frame(maxHeight: 360)
                            .accessibilityLabel("Preview of the image sent to the agent")
                        Text("\(Int(img.size.width))×\(Int(img.size.height)) px").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                Section("Note for the agent") {
                    TextField("e.g. move the save button to the top right", text: $note, axis: .vertical).lineLimit(2...6)
                        .onChange(of: note) { _, v in if v.count > Self.maxText { note = String(v.prefix(Self.maxText)) } }
                }
                if !doc.frames.isEmpty {
                    Section(doc.isStoryboard ? "Storyboard" : "Scope") {
                        Picker("Send", selection: $frameId) {
                            Text(doc.isStoryboard ? "All steps" : "Whole canvas").tag(String?.none)
                            ForEach(doc.frames.sorted { $0.order < $1.order }) { f in Text(f.title).tag(Optional(f.id)) }
                        }
                    }
                }
                if !app.sync.projects.isEmpty || project != nil {
                    Section("Project") {
                        Picker("Project", selection: $project) {
                            Text("None").tag(String?.none)
                            ForEach(Array(Set(app.sync.projects + [project].compactMap { $0 })).sorted(), id: \.self) {
                                Text($0).tag(Optional($0))
                            }
                        }
                    }
                }
                Section {
                    Text("Sketches leave this iPad only for your Mac. Your agent sends the image to its model provider when it calls get_sketch.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Send to Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        var d = doc
                        d.note = note
                        finish(d == doc ? nil : d)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "Saving…" : "Send") { Task { await send() } }
                        .disabled(preview == nil || sending)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .task(id: frameId) { preview = app.preview(doc, drawing: drawing, frameId: frameId) }
        }
    }

    private func send() async {
        guard let preview else { return }
        sending = true
        let ok = await app.commit(doc, drawing: drawing, preview: preview, note: note,
                                  frameId: frameId, project: project, viewport: viewport)
        sending = false
        if ok, let updated = app.canvases.first(where: { $0.id == doc.id }) { finish(updated) }
    }
}

/// Frames / storyboard steps and shapes: rename, time, reorder, delete.
struct ItemsSheet: View {
    @Binding var doc: CanvasDocument
    let controller: CanvasController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Storyboard (frames are successive states)", isOn: Binding(
                        get: { doc.isStoryboard },
                        set: { on in
                            doc.intent = on ? "storyboard" : "layout"
                            for i in doc.frames.indices where on && doc.frames[i].durationMs == nil {
                                doc.frames[i].durationMs = 250
                                doc.frames[i].easing = "easeInOut"
                            }
                        }))
                }
                Section(doc.isStoryboard ? "Steps" : "Frames") {
                    if doc.frames.isEmpty { Text("No frames. Turn on Storyboard to work in steps.").foregroundStyle(.secondary) }
                    ForEach($doc.frames.sorted { $0.wrappedValue.order < $1.wrappedValue.order }) { $f in
                        VStack(alignment: .leading) {
                            TextField("Title", text: $f.title)
                            if doc.isStoryboard {
                                Stepper("Duration \(f.durationMs ?? 0) ms", value: Binding(
                                    get: { f.durationMs ?? 0 }, set: { f.durationMs = max(0, $0) }), in: 0...10_000, step: 50)
                                Picker("Easing", selection: Binding(get: { f.easing ?? "linear" }, set: { f.easing = $0 })) {
                                    ForEach(["linear", "easeIn", "easeOut", "easeInOut", "spring"], id: \.self) { Text($0) }
                                }
                            }
                        }
                        .swipeActions { Button("Delete", role: .destructive) { controller.removeFrame(f.id) } }
                    }
                    .onMove { from, to in
                        var ordered = doc.frames.sorted { $0.order < $1.order }
                        ordered.move(fromOffsets: from, toOffset: to)
                        for (i, f) in ordered.enumerated() {
                            if let j = doc.frames.firstIndex(where: { $0.id == f.id }) { doc.frames[j].order = i }
                        }
                    }
                }
                if !doc.shapes.isEmpty {
                    // Shapes from older canvases (the shape tools were removed); they can still be deleted.
                    Section("Shapes") {
                        ForEach(doc.shapes) { s in
                            Text(describe(s))
                                .swipeActions { Button("Delete", role: .destructive) { controller.removeShape(s.id) } }
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(doc.isStoryboard ? "Storyboard" : "Frames & shapes")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() } } }
        }
    }

    private func describe(_ s: ArrakisCore.Shape) -> String {
        switch s.kind {
        case .text: "Text “\(s.text ?? "")”"
        case .measure: "Measure " + (s.value.map { "\(Renderer.fmt($0))\(s.unit ?? "")" } ?? "(no value)")
        default: s.kind.rawValue.capitalized
        }
    }
}
