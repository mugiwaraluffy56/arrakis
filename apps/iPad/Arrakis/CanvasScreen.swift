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
    @State var doc: CanvasDocument
    @State private var drawing: PKDrawing
    @State private var baseImage: UIImage?
    @State private var showDone = false
    @State private var showItems = false
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var confirmDelete = false
    @State private var controller = CanvasController()
    @State private var saveTask: Task<Void, Never>?
    @State private var liveTask: Task<Void, Never>?
    @State private var lastLivePush = Date.distantPast
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?
    @FocusState private var noteFocused: Bool
    let actions: RootActions

    init(doc: CanvasDocument, store: CanvasStore, actions: RootActions) {
        var doc = doc
        let drawing = store.loadDrawing(doc.id)
        // Canvases made before the infinite canvas (or near an edge) get room to grow on open.
        if let grown = doc.grownSize(inkBounds: drawing.strokes.isEmpty ? nil : drawing.bounds) { doc.size = grown }
        _doc = State(initialValue: doc)
        _drawing = State(initialValue: drawing)
        _baseImage = State(initialValue: store.baseImageData(doc).flatMap(UIImage.init(data:)))
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ZStack {
                CanvasHostView(doc: $doc, initialDrawing: drawing, baseImage: baseImage, fingerDrawing: fingerDrawing,
                               onDrawingChanged: drawingChanged, controller: controller)
                    .ignoresSafeArea(.container, edges: .bottom)
                    .ignoresSafeArea(.keyboard)
                overlays
            }
            .background(Theme.paper.ignoresSafeArea())
        }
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
        .onChange(of: app.status(of: doc.lastSnapshotId)) { _, s in if let s { show(statusText(s)) } }
        .task { app.pushLive(doc, drawing: drawing) } // the open canvas is what the agent sees
        .onDisappear { flushSave() }
        .sheet(isPresented: $showDone) {
            DoneSheet(doc: doc, drawing: drawing) { updated in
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

    private var topBar: some View {
        HStack(spacing: 5) {
            HStack(spacing: 9) {
                ArrakisMark().frame(width: 37, height: 38)
                Text("Arrakis").font(Theme.font(23, bold: true)).tracking(-1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            divider
            titleMenu
            Spacer(minLength: 8)
            macButton
            divider
            Button { actions.show(.inbox) } label: {
                Image(systemName: "tray").overlay(alignment: .topTrailing) {
                    if app.sync.unreadCount > 0 {
                        Text("\(app.sync.unreadCount)").font(Theme.font(12, bold: true)).foregroundStyle(.white)
                            .padding(.horizontal, 5).frame(minWidth: 19, minHeight: 19)
                            .background(Capsule().fill(Theme.accent).stroke(.white, lineWidth: 2))
                            .offset(x: 12, y: -12)
                    }
                }
            }
            .buttonStyle(IconButtonStyle())
            .accessibilityLabel(app.sync.unreadCount > 0 ? "Inbox, \(app.sync.unreadCount) unread" : "Inbox")
            Button { actions.show(.history) } label: { Image(systemName: "clock.arrow.circlepath") }
                .buttonStyle(IconButtonStyle()).accessibilityLabel("History")
            Button { actions.show(.settings) } label: { Image(systemName: "gearshape") }
                .buttonStyle(IconButtonStyle()).accessibilityLabel("Settings")
        }
        .padding(.horizontal, 22)
        .frame(height: 64)
        .background(Color.white.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private var divider: some View {
        Rectangle().fill(Theme.border).frame(width: 1, height: 23).padding(.horizontal, 10)
    }

    private var titleMenu: some View {
        Menu {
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
                Button("Rename…", systemImage: "pencil") { newTitle = doc.title; renaming = true }
                Button(doc.isStoryboard ? "Storyboard steps…" : "Frames & storyboard…", systemImage: "rectangle.split.3x1") {
                    showItems = true
                }
                Button("Delete canvas…", systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
        } label: {
            HStack(spacing: 6) {
                Text(doc.title).font(Theme.font(16)).tracking(-0.3).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .frame(maxWidth: 360, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Canvas: \(doc.title)")
        .accessibilityHint("Switch, create, rename or delete canvases")
    }

    private var macButton: some View {
        let (dot, text): (Color, String) = switch app.sync.connection {
        case .connected(let name): (Theme.live, app.isLive ? "Live · \(name)" : name)
        case .connecting: (Color(white: 0.6), "Connecting…")
        case .offline: (Color(white: 0.6), "Mac offline")
        case .unpaired: (Theme.accent, "Pair your Mac")
        }
        return Button { actions.show(.settings) } label: {
            HStack(spacing: 8) {
                Circle().fill(dot).frame(width: 8, height: 8)
                Image(systemName: "laptopcomputer").font(.system(size: 18))
                Text(text).font(Theme.font(15)).lineLimit(1)
            }
            .foregroundStyle(Color(red: 0x48 / 255, green: 0x49 / 255, blue: 0x43 / 255))
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(app.isLive ? "\(app.connectionText). Live: your agent sees this canvas" : app.connectionText)
        .accessibilityHint("Opens Settings")
    }

    // MARK: Floating controls

    private var overlays: some View {
        ZStack {
            VStack {
                HStack(alignment: .top) {
                    undoPill
                    Spacer()
                    zoomPill
                }
                Spacer()
                HStack(alignment: .bottom) {
                    newMenu
                    Spacer()
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 28)

            HStack {
                toolRail
                Spacer()
            }
            .padding(.leading, 24)

            VStack(spacing: 12) {
                Spacer()
                if let toast {
                    Text(toast).font(Theme.font(14)).foregroundStyle(.white)
                        .padding(.horizontal, 15).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0.15, green: 0.15, blue: 0.125)))
                        .transition(.opacity)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                noteBar
            }
            .padding(.bottom, 26)
            .animation(.easeOut(duration: 0.2), value: toast)
        }
    }

    private var undoPill: some View {
        HStack(spacing: 0) {
            Button { controller.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .keyboardShortcut("z", modifiers: .command).accessibilityLabel("Undo")
                .disabled(!controller.canUndo)
            Button { controller.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift]).accessibilityLabel("Redo")
                .disabled(!controller.canRedo)
        }
        .buttonStyle(IconButtonStyle())
        .floatingCard()
    }

    private var zoomPill: some View {
        HStack(spacing: 0) {
            Button { controller.zoom(by: 1 / 1.25) } label: { Image(systemName: "minus") }
                .keyboardShortcut("-", modifiers: .command).accessibilityLabel("Zoom out")
            Button { controller.zoomToFit() } label: {
                Text("\(Int((controller.zoomScale * 100).rounded()))%").font(Theme.font(15)).monospacedDigit()
                    .frame(minWidth: 52)
            }
            .keyboardShortcut("0", modifiers: .command)
            .accessibilityLabel("Zoom \(Int((controller.zoomScale * 100).rounded())) percent")
            .accessibilityHint("Zoom to fit")
            Button { controller.zoom(by: 1.25) } label: { Image(systemName: "plus") }
                .keyboardShortcut("=", modifiers: .command).accessibilityLabel("Zoom in")
            Rectangle().fill(Theme.border).frame(width: 1, height: 23).padding(.horizontal, 2)
            Button { controller.zoomToFit() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .accessibilityLabel("Zoom to fit")
        }
        .buttonStyle(IconButtonStyle())
        .floatingCard()
    }

    private var toolRail: some View {
        VStack(spacing: 3) {
            ForEach(DrawTool.allCases) { t in
                Button { controller.select(t) } label: { Image(systemName: t.symbol).font(.system(size: 22)) }
                    .buttonStyle(IconButtonStyle(active: controller.tool == t))
                    .frame(width: 46, height: 46)
                    .accessibilityLabel(t.title)
                    .accessibilityAddTraits(controller.tool == t ? .isSelected : [])
            }
            Rectangle().fill(Theme.border).frame(width: 31, height: 1).padding(.vertical, 5)
            Menu {
                Picker("Color", selection: $controller.color) {
                    ForEach(InkColor.palette) { c in
                        Label { Text(c.name) } icon: { Image(systemName: "circle.fill").foregroundStyle(Color(uiColor: c.ui)) }
                            .tag(c)
                    }
                }
            } label: {
                Circle().fill(Color(uiColor: controller.color.ui)).frame(width: 24, height: 24)
                    .overlay(Circle().stroke(Color(red: 0.87, green: 0.87, blue: 0.85), lineWidth: 1).padding(-4))
                    .frame(width: 46, height: 46).contentShape(Rectangle())
            }
            .accessibilityLabel("Color: \(controller.color.name)")
            Menu {
                Picker("Width", selection: $controller.width) {
                    ForEach(InkWidth.allCases) { w in Text(w.title).tag(w) }
                }
            } label: {
                Circle().fill(Theme.ink).frame(width: 4 + controller.width.rawValue * 1.25, height: 4 + controller.width.rawValue * 1.25)
                    .frame(width: 46, height: 46).contentShape(Rectangle())
            }
            .accessibilityLabel("Width: \(controller.width.title)")
        }
        .padding(3)
        .floatingCard()
    }

    private var newMenu: some View {
        Menu {
            Button("New sketch", systemImage: "scribble") { flushSave(); app.newCanvas() }
            Button("New storyboard", systemImage: "film") { flushSave(); app.newCanvas(storyboard: true) }
        } label: {
            Image(systemName: "plus").font(.system(size: 19)).foregroundStyle(Theme.ink).frame(width: 44, height: 44)
        }
        .floatingCard()
        .accessibilityLabel("New canvas")
        .opacity(noteFocused ? 0 : 1) // the keyboard lifts the note bar over it
    }

    private var noteBar: some View {
        HStack(spacing: 3) {
            Menu {
                Button("Import photo", systemImage: "photo") { actions.importPhoto() }
                Button("Import file", systemImage: "folder") { actions.importFile() }
            } label: {
                Image(systemName: "paperclip").font(.system(size: 19))
                    .foregroundStyle(Color(red: 0x68 / 255, green: 0x68 / 255, blue: 0x65 / 255))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Import an image to annotate")
            TextField("Add a note for your agent…", text: $doc.note)
                .font(Theme.font(16))
                .focused($noteFocused)
                .submitLabel(.done)
                .padding(.horizontal, 5)
                .onChange(of: doc.note) { _, v in if v.count > DoneSheet.maxText { doc.note = String(v.prefix(DoneSheet.maxText)) } }
                .accessibilityLabel("Note for agent")
            Button {
                noteFocused = false
                flushSave()
                showDone = true
            } label: {
                HStack(spacing: 6) {
                    Text("Done")
                    Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold))
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityHint("Preview and send this sketch to your Mac")
        }
        .padding(5)
        .frame(width: 540)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .stroke(noteFocused ? Color(red: 0xdb / 255, green: 0x97 / 255, blue: 0x71 / 255) : Theme.border, lineWidth: 1))
        .shadow(color: Color(red: 0.16, green: 0.14, blue: 0.07).opacity(0.06), radius: 9, y: 4)
    }

    // MARK: Behavior

    private func drawingChanged(_ d: PKDrawing) {
        drawing = d
        if let grown = doc.grownSize(inkBounds: d.strokes.isEmpty ? nil : d.bounds) { doc.size = grown }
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
            app.pushLive(doc, drawing: drawing)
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

/// Preview of the exact image the agent will see, plus note, scope and project.
struct DoneSheet: View {
    @Environment(AppModel.self) private var app
    let doc: CanvasDocument
    let drawing: PKDrawing
    let finish: (CanvasDocument?) -> Void

    @State private var note: String
    @State private var frameId: String?
    @State private var project: String?
    @State private var preview: AppModel.DonePreview?
    @State private var sending = false
    /// Matches the Mac's manifest validation for note length.
    static let maxText = 10_000

    init(doc: CanvasDocument, drawing: PKDrawing, finish: @escaping (CanvasDocument?) -> Void) {
        self.doc = doc
        self.drawing = drawing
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
                                  frameId: frameId, project: project)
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
