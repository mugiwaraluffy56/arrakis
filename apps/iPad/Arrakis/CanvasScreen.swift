import ArrakisClient
import ArrakisCore
import PencilKit
import SwiftUI

struct CanvasScreen: View {
    @Environment(AppModel.self) private var app
    @AppStorage("fingerDrawing") private var fingerDrawing = false
    @State var doc: CanvasDocument
    @State private var drawing: PKDrawing
    @State private var baseImage: UIImage?
    @State private var tool: CanvasTool = .ink
    @State private var request: CanvasRequest?
    @State private var showDone = false
    @State private var showItems = false
    @State private var controller = CanvasController()
    @State private var saveTask: Task<Void, Never>?
    @State private var liveTask: Task<Void, Never>?
    @State private var lastLivePush = Date.distantPast
    @State private var textValue = ""
    @State private var measureValue = ""
    @State private var measureUnit = "px"

    init(doc: CanvasDocument, store: CanvasStore) {
        _doc = State(initialValue: doc)
        _drawing = State(initialValue: store.loadDrawing(doc.id))
        _baseImage = State(initialValue: store.baseImageData(doc).flatMap(UIImage.init(data:)))
    }

    var body: some View {
        CanvasHostView(doc: $doc, initialDrawing: drawing, baseImage: baseImage, tool: tool, fingerDrawing: fingerDrawing,
                       onDrawingChanged: { d in drawing = d; scheduleSave(); scheduleLive() },
                       onRequest: { request = $0 }, controller: controller)
            .ignoresSafeArea(.container, edges: .bottom)
            .onAppear {
                controller.mutate = { change in
                    change(&doc)
                    doc.updatedAt = Date()
                }
            }
            .onChange(of: doc) { _, _ in scheduleSave() }
            .onChange(of: doc.liveContent) { _, _ in scheduleLive() }
            .task { app.pushLive(doc, drawing: drawing) } // the open canvas is what the agent sees
            .onDisappear { flushSave() }
            .toolbar { toolbar }
            .navigationTitle(doc.title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top) { statusBar }
            .sheet(isPresented: $showDone) {
                DoneSheet(doc: doc, drawing: drawing) { updated in
                    if let updated { doc = updated }
                    showDone = false
                }
            }
            .sheet(isPresented: $showItems) { ItemsSheet(doc: $doc, controller: controller) }
            .alert("Text", isPresented: Binding(get: { if case .text = request { true } else { false } }, set: { if !$0 { request = nil } })) {
                TextField("Label", text: $textValue)
                Button("Add") {
                    if case .text(let p) = request, !textValue.isEmpty {
                        controller.addShape(ArrakisCore.Shape(kind: .text, from: [p.x, p.y], to: [p.x, p.y], text: textValue,
                                                  z: (doc.shapes.map(\.z).max() ?? 0) + 1))
                    }
                    textValue = ""; request = nil
                }
                Button("Cancel", role: .cancel) { textValue = ""; request = nil }
            }
            .alert("Measurement", isPresented: Binding(get: { if case .measure = request { true } else { false } }, set: { if !$0 { request = nil } })) {
                TextField("Value (leave empty if unknown)", text: $measureValue).keyboardType(.decimalPad)
                TextField("Unit", text: $measureUnit)
                Button("Add") {
                    if case .measure(let a, let b) = request {
                        let v = Double(measureValue.replacingOccurrences(of: ",", with: "."))
                        controller.addShape(ArrakisCore.Shape(kind: .measure, from: [a.x, a.y], to: [b.x, b.y], value: v,
                                                  unit: v == nil ? nil : measureUnit, z: (doc.shapes.map(\.z).max() ?? 0) + 1))
                    }
                    measureValue = ""; request = nil
                }
                Button("Cancel", role: .cancel) { measureValue = ""; request = nil }
            } message: {
                Text("Typed values are sent as exact. Without a value the agent treats the length as approximate.")
            }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button { controller.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .keyboardShortcut("z", modifiers: .command).accessibilityLabel("Undo")
            Button { controller.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .keyboardShortcut("z", modifiers: [.command, .shift]).accessibilityLabel("Redo")
            Button { controller.zoomToFit() } label: { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }
                .accessibilityLabel("Zoom to fit")
        }
        ToolbarItem(placement: .principal) {
            Picker("Tool", selection: $tool) {
                ForEach(CanvasTool.allCases) { t in
                    Text(t.label).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 600)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { showItems = true } label: { Image(systemName: "list.bullet.rectangle") }
                .accessibilityLabel(doc.isStoryboard ? "Storyboard steps and shapes" : "Frames and shapes")
            Button {
                flushSave()
                showDone = true
            } label: {
                Text("Done").bold()
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(.borderedProminent)
            .accessibilityHint("Preview and send this sketch to your Mac")
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Image(systemName: app.isConnected ? "checkmark.circle.fill" : "wifi.slash")
                .foregroundStyle(app.isConnected ? .green : .secondary)
                .accessibilityHidden(true)
            Text(app.connectionText).font(.caption)
            if app.isLive {
                Text("· Live: your agent sees this canvas").font(.caption.bold()).foregroundStyle(.green)
            }
            if let s = app.status(of: doc.lastSnapshotId) {
                Text("·").foregroundStyle(.secondary)
                Text(statusText(s)).font(.caption.bold())
            }
            if !app.isConnected && app.sync.pendingCount > 0 {
                Text("· Saved on iPad. Will send when the Mac reconnects.").font(.caption).foregroundStyle(.secondary)
            }
            if tool != .ink {
                Text("· Drag to add \(tool.label.lowercased()); two fingers to pan").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 4)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }

    private func statusText(_ s: HistoryItem.Status) -> String {
        switch s {
        case .pending: app.sync.uploading == doc.lastSnapshotId ? "Sending…" : "Saved on iPad"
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
        // Deleted from the sidebar while open: saving now would resurrect it.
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
                    if doc.frames.isEmpty { Text("Use the Frame tool to drag out a frame.").foregroundStyle(.secondary) }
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
                Section("Shapes") {
                    if doc.shapes.isEmpty { Text("No shapes yet.").foregroundStyle(.secondary) }
                    ForEach(doc.shapes) { s in
                        HStack {
                            Image(systemName: CanvasTool(rawValue: s.kind.rawValue)?.symbol ?? "square")
                            Text(describe(s))
                        }
                        .swipeActions { Button("Delete", role: .destructive) { controller.removeShape(s.id) } }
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
