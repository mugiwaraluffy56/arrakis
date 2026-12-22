import SwiftUI

@main
struct ArrakisPadApp: App {
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var phase
    @State private var launched = false

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .task {
                    guard !launched else { return }
                    launched = true
                    await app.launch()
                    if phase == .active { await app.foreground() }
                }
                .onChange(of: phase) { _, p in
                    // Sync only while visible; drafts are already on disk via autosave.
                    Task { if p == .active { await app.foreground() } else if p == .background { await app.background() } }
                }
        }
    }
}
