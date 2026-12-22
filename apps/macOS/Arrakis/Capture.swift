import AppKit
import ArrakisCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Still-image capture of one user-chosen window or display via the system content picker (F09).
/// The picker is the consent: nothing is captured until the user selects content, and only that content.
/// SCContentFilter isn't Sendable; it is handed once from the picker callback to the main actor and not shared.
private struct FilterBox: @unchecked Sendable { let filter: SCContentFilter? }

@MainActor
final class WindowCapture: NSObject, SCContentSharingPickerObserver {
    private var continuation: CheckedContinuation<FilterBox, Never>?

    func pickAndCapture() async throws -> Data? {
        let picker = SCContentSharingPicker.shared
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow, .singleDisplay]
        picker.defaultConfiguration = config
        picker.add(self)
        picker.isActive = true
        defer {
            picker.remove(self)
            picker.isActive = false
        }
        let box = await withCheckedContinuation { (c: CheckedContinuation<FilterBox, Never>) in
            continuation = c
            picker.present()
        }
        guard let filter = box.filter else { return nil }
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(filter.contentRect.width * scale)
        cfg.height = Int(filter.contentRect.height * scale)
        cfg.showsCursor = false
        let image = try await Self.capture(FilterBox(filter: filter), cfg)
        return try ImageTools.pngData(image)
    }

    private nonisolated static func capture(_ box: FilterBox, _ cfg: SCStreamConfiguration) async throws -> CGImage {
        try await SCScreenshotManager.captureImage(contentFilter: box.filter!, configuration: cfg)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        let box = FilterBox(filter: filter)
        Task { @MainActor in self.finish(box) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.finish(FilterBox(filter: nil)) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Task { @MainActor in self.finish(FilterBox(filter: nil)) }
    }

    private func finish(_ box: FilterBox) {
        continuation?.resume(returning: box)
        continuation = nil
    }
}

@MainActor
enum FilePick {
    static func chooseImage() -> Data? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an image to send to the iPad"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try? OutboxStore.readImageFile(at: url.path)
    }
}
