import CoreGraphics
import Foundation
@testable import ArrakisCore

enum TestSupport {
    static func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Solid-color PNG of the given size.
    static func png(width: Int, height: Int, gray: CGFloat = 0.5) throws -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: gray, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try ImageTools.pngData(ctx.makeImage()!)
    }

    static func manifest(files: [String: Data], id: String = UUID().uuidString, project: String? = nil,
                         createdAt: Date = Date()) -> SnapshotManifest {
        SnapshotManifest(snapshotId: id, createdAt: createdAt, note: "test note", canvas: CanvasSize(width: 100, height: 80),
                         exportRect: Rect(x: 0, y: 0, width: 100, height: 80), exportScale: 2, project: project,
                         files: files.mapValues(sha256Hex))
    }
}
