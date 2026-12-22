import Foundation

/// Current on-disk and on-wire manifest schema. Bump on incompatible change.
public let manifestSchemaVersion = 1

/// Axis-aligned rectangle in a stated coordinate space.
public struct Rect: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var area: Double { max(0, width) * max(0, height) }

    public func intersection(_ other: Rect) -> Rect? {
        let nx = max(x, other.x), ny = max(y, other.y)
        let mx = min(maxX, other.maxX), my = min(maxY, other.maxY)
        guard mx > nx, my > ny else { return nil }
        return Rect(x: nx, y: ny, width: mx - nx, height: my - ny)
    }

    public func union(_ other: Rect) -> Rect {
        let nx = min(x, other.x), ny = min(y, other.y)
        return Rect(x: nx, y: ny, width: max(maxX, other.maxX) - nx, height: max(maxY, other.maxY) - ny)
    }

    public func insetBy(_ d: Double) -> Rect { Rect(x: x + d, y: y + d, width: width - 2 * d, height: height - 2 * d) }

    /// Gap between two rects along the axis where they are farthest apart; 0 when they touch or overlap.
    public func distance(to other: Rect) -> Double {
        let dx = max(0, max(other.x - maxX, x - other.maxX))
        let dy = max(0, max(other.y - maxY, y - other.maxY))
        return max(dx, dy)
    }

    public func contains(_ other: Rect) -> Bool {
        other.x >= x && other.y >= y && other.maxX <= maxX && other.maxY <= maxY
    }
}

/// Affine transform `[a, b, c, d, tx, ty]`: x' = a*x + c*y + tx, y' = b*x + d*y + ty.
public struct Affine: Codable, Sendable, Hashable {
    public var a, b, c, d, tx, ty: Double

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    public static let identity = Affine(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public static func scale(_ s: Double, tx: Double = 0, ty: Double = 0) -> Affine {
        Affine(a: s, b: 0, c: 0, d: s, tx: tx, ty: ty)
    }

    public func apply(x: Double, y: Double) -> (x: Double, y: Double) {
        (a * x + c * y + tx, b * x + d * y + ty)
    }

    public var determinant: Double { a * d - b * c }

    public func inverted() -> Affine? {
        let det = determinant
        guard abs(det) > 1e-12 else { return nil }
        let ia = d / det, ib = -b / det, ic = -c / det, id = a / det
        return Affine(a: ia, b: ib, c: ic, d: id,
                      tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
    }

    /// Bounding box of `rect` after transformation.
    public func apply(_ rect: Rect) -> Rect {
        let pts = [apply(x: rect.x, y: rect.y), apply(x: rect.maxX, y: rect.y),
                   apply(x: rect.x, y: rect.maxY), apply(x: rect.maxX, y: rect.maxY)]
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return Rect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    // Codable as a 6-element array, matching docs/canvas-and-storage.md.
    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var v: [Double] = []
        while !container.isAtEnd { v.append(try container.decode(Double.self)) }
        guard v.count == 6 else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "affine needs 6 numbers, got \(v.count)")
        }
        self.init(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(contentsOf: [a, b, c, d, tx, ty])
    }
}

/// Provenance of a captured screenshot (Playwright helper, Mac capture, import).
public struct CaptureInfo: Codable, Sendable, Hashable {
    public var url: String?
    /// CSS viewport `[width, height]`.
    public var viewport: [Double]?
    /// Device pixel ratio: screenshot pixels per CSS pixel.
    public var dpr: Double?
    /// Page scroll offset `[x, y]` in CSS pixels at capture time.
    public var scroll: [Double]?
    /// True when the screenshot covers the full scrollable page, not just the viewport.
    public var fullPage: Bool?
    public var gitCommit: String?
    public var gitDirty: Bool?
    public var capturedAt: Date?
    public var source: String?

    public init(url: String? = nil, viewport: [Double]? = nil, dpr: Double? = nil, scroll: [Double]? = nil,
                fullPage: Bool? = nil, gitCommit: String? = nil, gitDirty: Bool? = nil,
                capturedAt: Date? = nil, source: String? = nil) {
        self.url = url; self.viewport = viewport; self.dpr = dpr; self.scroll = scroll
        self.fullPage = fullPage; self.gitCommit = gitCommit; self.gitDirty = gitDirty
        self.capturedAt = capturedAt; self.source = source
    }
}

/// A visible DOM element box captured with a screenshot, in CSS pixels relative to the page (document) origin.
public struct ElementBox: Codable, Sendable, Hashable {
    public var selector: String
    public var label: String?
    public var role: String?
    public var testId: String?
    public var rect: Rect

    public init(selector: String, label: String? = nil, role: String? = nil, testId: String? = nil, rect: Rect) {
        self.selector = selector; self.label = label; self.role = role; self.testId = testId; self.rect = rect
    }
}

/// Base image under the user's ink, usually a screenshot the agent sent.
public struct BaseImageInfo: Codable, Sendable, Hashable {
    public var sha256: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Maps base image pixels to canvas points.
    public var transform: Affine
    public var capture: CaptureInfo?
    public var elements: [ElementBox]?
    /// Outbox image this base came from, when the agent sent it.
    public var sourceImageId: String?

    public init(sha256: String, pixelWidth: Int, pixelHeight: Int, transform: Affine,
                capture: CaptureInfo? = nil, elements: [ElementBox]? = nil, sourceImageId: String? = nil) {
        self.sha256 = sha256; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.transform = transform; self.capture = capture; self.elements = elements
        self.sourceImageId = sourceImageId
    }
}

/// Structured vector shape (F07). Coordinates are canvas points.
public struct Shape: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case rectangle, line, arrow, measure, text
    }

    public var id: String
    public var kind: Kind
    /// Start point `[x, y]`.
    public var from: [Double]
    /// End point `[x, y]` (opposite corner for rectangles).
    public var to: [Double]
    public var text: String?
    /// For `measure`: explicit value and unit the user typed, e.g. 12 "px". Never inferred.
    public var value: Double?
    public var unit: String?
    public var color: String?
    public var z: Int
    public var group: String?

    public init(id: String = UUID().uuidString, kind: Kind, from: [Double], to: [Double], text: String? = nil,
                value: Double? = nil, unit: String? = nil, color: String? = nil, z: Int = 0, group: String? = nil) {
        self.id = id; self.kind = kind; self.from = from; self.to = to; self.text = text
        self.value = value; self.unit = unit; self.color = color; self.z = z; self.group = group
    }

    public var bounds: Rect {
        let x0 = min(from[0], to[0]), y0 = min(from[1], to[1])
        return Rect(x: x0, y: y0, width: abs(to[0] - from[0]), height: abs(to[1] - from[1]))
    }
}

/// Named rectangular frame on a canvas (F07 multiple frames, F11 storyboard steps).
public struct FrameInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var rect: Rect
    public var order: Int
    /// Storyboard timing (F11). Nil for plain layout frames.
    public var durationMs: Int?
    public var easing: String?

    public init(id: String = UUID().uuidString, title: String, rect: Rect, order: Int,
                durationMs: Int? = nil, easing: String? = nil) {
        self.id = id; self.title = title; self.rect = rect; self.order = order
        self.durationMs = durationMs; self.easing = easing
    }
}

public struct CanvasSize: Codable, Sendable, Hashable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
}

/// One ink stroke as metadata (no points): lets an agent tell new marks from old and follow drawing order.
public struct StrokeInfo: Codable, Sendable, Hashable {
    /// Stable for the stroke's lifetime on the iPad.
    public var id: String
    /// Canvas points.
    public var bounds: Rect
    public var createdAt: Date
    /// "pen", "marker", "pencil", …
    public var tool: String
    /// `#rrggbb` as drawn in light mode.
    public var color: String?

    public init(id: String, bounds: Rect, createdAt: Date, tool: String, color: String? = nil) {
        self.id = id; self.bounds = bounds; self.createdAt = createdAt; self.tool = tool; self.color = color
    }
}

/// Committed snapshot created when the user taps Done. Immutable once stored.
public struct SnapshotManifest: Codable, Sendable, Hashable, Identifiable {
    public var schema: Int
    public var snapshotId: String
    public var createdAt: Date
    public var note: String?
    public var canvas: CanvasSize
    /// Region of the canvas (canvas points) that `composite.png` covers.
    public var exportRect: Rect
    /// Pixels per canvas point in `composite.png`.
    public var exportScale: Double
    public var replyTo: String?
    public var project: String?
    public var base: BaseImageInfo?
    public var shapes: [Shape]?
    /// Bounding boxes of ink stroke clusters, canvas points.
    public var inkRegions: [Rect]?
    public var frames: [FrameInfo]?
    /// Set when the user exported a single frame.
    public var selectedFrameId: String?
    /// "layout" (default) or "storyboard" (F11).
    public var intent: String?
    /// File name → SHA-256 hex. `composite.png` is always present.
    public var files: [String: String]
    /// The iPad canvas this came from; stable across live updates and Done.
    public var canvasId: String?
    /// Canvas rect (points) visible on the iPad screen when this was made.
    public var viewport: Rect?
    /// Newest strokes (up to a cap), oldest first. Nil from older iPad apps.
    public var strokes: [StrokeInfo]?

    public var id: String { snapshotId }

    public init(snapshotId: String = UUID().uuidString, createdAt: Date = Date(), note: String? = nil,
                canvas: CanvasSize, exportRect: Rect, exportScale: Double, replyTo: String? = nil,
                project: String? = nil, base: BaseImageInfo? = nil, shapes: [Shape]? = nil,
                inkRegions: [Rect]? = nil, frames: [FrameInfo]? = nil, selectedFrameId: String? = nil,
                intent: String? = nil, files: [String: String], canvasId: String? = nil, viewport: Rect? = nil,
                strokes: [StrokeInfo]? = nil) {
        self.schema = manifestSchemaVersion
        self.snapshotId = snapshotId; self.createdAt = createdAt; self.note = note; self.canvas = canvas
        self.exportRect = exportRect; self.exportScale = exportScale; self.replyTo = replyTo
        self.project = project; self.base = base; self.shapes = shapes; self.inkRegions = inkRegions
        self.frames = frames; self.selectedFrameId = selectedFrameId; self.intent = intent
        self.files = files
        self.canvasId = canvasId; self.viewport = viewport; self.strokes = strokes
    }

    /// Canvas point → composite pixel.
    public var canvasToComposite: Affine {
        Affine.scale(exportScale, tx: -exportRect.x * exportScale, ty: -exportRect.y * exportScale)
    }
}

/// Image an agent (or the Mac menu bar) sent to the iPad. Immutable once queued.
public struct OutboxManifest: Codable, Sendable, Hashable, Identifiable {
    public var schema: Int
    public var imageId: String
    public var createdAt: Date
    public var message: String?
    public var sha256: String
    public var byteCount: Int
    public var mimeType: String
    public var fileName: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var capture: CaptureInfo?
    public var elements: [ElementBox]?
    public var project: String?

    public var id: String { imageId }

    public init(imageId: String = UUID().uuidString, createdAt: Date = Date(), message: String?, sha256: String,
                byteCount: Int, mimeType: String, fileName: String, pixelWidth: Int, pixelHeight: Int,
                capture: CaptureInfo?, elements: [ElementBox]?, project: String?) {
        self.schema = manifestSchemaVersion
        self.imageId = imageId; self.createdAt = createdAt; self.message = message; self.sha256 = sha256
        self.byteCount = byteCount; self.mimeType = mimeType; self.fileName = fileName
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.capture = capture
        self.elements = elements; self.project = project
    }
}

public enum ArrakisJSON {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(formatDate(date))
        }
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            let text = try c.decode(String.self)
            guard let date = parseDate(text) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "invalid ISO 8601 date: \(text)")
            }
            return date
        }
        return d
    }

    /// ISO 8601 UTC with exactly three fractional digits, derived from integer milliseconds so
    /// encode → decode → encode is byte-identical (manifest equality relies on it).
    public static func formatDate(_ date: Date) -> String {
        let ms = Int64((date.timeIntervalSince1970 * 1000).rounded())
        let secs = ms >= 0 ? ms / 1000 : (ms - 999) / 1000
        let frac = ms - secs * 1000
        let base = Date(timeIntervalSince1970: TimeInterval(secs)).formatted(.iso8601) // yyyy-MM-ddTHH:mm:ssZ
        return String(base.dropLast()) + String(format: ".%03lldZ", frac)
    }

    public static func parseDate(_ text: String) -> Date? {
        guard text.hasSuffix("Z") else { return nil }
        let body = text.dropLast()
        let parts = body.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let base = try? Date(String(parts[0]) + "Z", strategy: .iso8601) else { return nil }
        guard parts.count == 2 else { return base }
        let digits = parts[1]
        guard !digits.isEmpty, digits.count <= 9, digits.allSatisfy(\.isNumber), let n = Int64(digits) else { return nil }
        var scale: Int64 = 1
        for _ in 0..<digits.count { scale *= 10 }
        // Round to whole milliseconds so values stay on the same grid formatDate uses.
        let ms = (Double(n) * 1000 / Double(scale)).rounded()
        return Date(timeIntervalSince1970: base.timeIntervalSince1970 + ms / 1000)
    }
}

/// UUID-shaped identifier check, applied before any ID is joined into a path.
public func isValidID(_ id: String) -> Bool {
    UUID(uuidString: id) != nil
}

/// Project tags are short slugs so they are safe in paths and filters.
public func isValidProject(_ project: String) -> Bool {
    !project.isEmpty && project.count <= 64 &&
        project.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." } &&
        project != "." && project != ".."
}
