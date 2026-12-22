import Foundation

/// One mark an agent draws on the user's canvas. Canvas points, same space as `get_sketch` reports.
public struct AgentMark: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case rectangle, ellipse, arrow, line, text
    }

    public var kind: Kind
    /// `[x, y]`. Rectangle/ellipse: one corner; arrow/line: start; text: top-left of the label.
    public var from: [Double]
    /// `[x, y]`. Rectangle/ellipse: opposite corner; arrow/line: end (arrowhead here). Ignored for text.
    public var to: [Double]?
    /// Label: the text of a `text` mark, or a caption next to any other kind.
    public var text: String?
    /// `#rrggbb`; nil uses the agent color.
    public var color: String?

    public init(kind: Kind, from: [Double], to: [Double]? = nil, text: String? = nil, color: String? = nil) {
        self.kind = kind; self.from = from; self.to = to; self.text = text; self.color = color
    }

    public var end: [Double] { to ?? from }
}

/// The agent's annotations for one iPad canvas. Kept apart from the user's ink: drawn on top on the iPad, never
/// exported in snapshots, hideable and removable by the user. A new layer replaces the previous one for its canvas.
public struct AgentLayer: Codable, Sendable, Hashable, Identifiable {
    public var schema: Int
    public var layerId: String
    public var canvasId: String
    public var createdAt: Date
    public var message: String?
    public var marks: [AgentMark]

    public var id: String { layerId }

    public static let maxMarks = 200
    public static let maxText = 500
    public static let maxMessage = 2_000
    /// Coordinates beyond this are certainly mistakes (canvases grow 4000 pt at a time).
    public static let maxCoordinate = 1_000_000.0

    public init(layerId: String = UUID().uuidString, canvasId: String, createdAt: Date = Date(), message: String?,
                marks: [AgentMark]) {
        self.schema = manifestSchemaVersion
        self.layerId = layerId; self.canvasId = canvasId; self.createdAt = createdAt
        self.message = message; self.marks = marks
    }

    /// Throws a message an agent can act on.
    public func validate() throws {
        guard schema == manifestSchemaVersion else { throw ArrakisError.schema("agent layer schema \(schema)") }
        guard isValidID(layerId) else { throw ArrakisError.invalidID(layerId) }
        guard isValidID(canvasId) else { throw ArrakisError.invalidID(canvasId) }
        if (message?.count ?? 0) > Self.maxMessage { throw ArrakisError.tooLarge("message exceeds \(Self.maxMessage) characters") }
        if marks.count > Self.maxMarks { throw ArrakisError.tooLarge("more than \(Self.maxMarks) marks") }
        for (i, m) in marks.enumerated() {
            let n = i + 1
            let points = [m.from] + (m.to.map { [$0] } ?? [])
            guard points.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isFinite && abs($0) <= Self.maxCoordinate } }) else {
                throw ArrakisError.conflict("mark \(n): points must be [x, y] canvas coordinates")
            }
            if m.kind != .text, m.to == nil { throw ArrakisError.conflict("mark \(n): \(m.kind.rawValue) needs `to`") }
            if m.kind == .text, (m.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ArrakisError.conflict("mark \(n): text mark needs `text`")
            }
            if (m.text?.count ?? 0) > Self.maxText { throw ArrakisError.tooLarge("mark \(n): text exceeds \(Self.maxText) characters") }
            if let c = m.color, !Self.isHexColor(c) { throw ArrakisError.conflict("mark \(n): color must be #rrggbb") }
        }
    }

    public static func isHexColor(_ s: String) -> Bool {
        s.count == 7 && s.first == "#" && s.dropFirst().allSatisfy(\.isHexDigit)
    }

    /// Canvas-point bounds of every mark (labels approximated), or nil when empty.
    public var bounds: Rect? {
        var r: Rect?
        for m in marks {
            let a = m.from, b = m.end
            var box = Rect(x: min(a[0], b[0]), y: min(a[1], b[1]), width: abs(b[0] - a[0]), height: abs(b[1] - a[1]))
            if let t = m.text, !t.isEmpty {
                box = box.union(Rect(x: b[0], y: b[1], width: Double(min(t.count, 60)) * 9 + 24, height: 40))
            }
            r = r.map { $0.union(box) } ?? box
        }
        return r
    }
}

/// Mac-side agent layers, one file per canvas (`annotations/<canvasId>.json`). The MCP server writes, the host
/// delivers the newest to the iPad. Clearing writes an empty layer so the iPad hears about it.
public struct AgentLayerStore: Sendable {
    public let storage: ArrakisStorage

    public init(storage: ArrakisStorage) { self.storage = storage }

    private func url(_ canvasId: String) throws -> URL {
        guard isValidID(canvasId) else { throw ArrakisError.invalidID(canvasId) }
        return storage.annotations.appendingPathComponent("\(canvasId.lowercased()).json")
    }

    public func save(_ layer: AgentLayer) throws {
        try layer.validate()
        try FileManager.default.ensureDirectory(storage.annotations)
        try AtomicFile.write(try ArrakisJSON.encoder().encode(layer), to: try url(layer.canvasId))
    }

    public func load(_ canvasId: String) throws -> AgentLayer? {
        let u = try url(canvasId)
        guard FileManager.default.fileExists(atPath: u.path) else { return nil }
        do {
            return try ArrakisJSON.decoder().decode(AgentLayer.self, from: Data(contentsOf: u))
        } catch {
            throw ArrakisError.io("cannot read agent layer for canvas \(canvasId): \(error.localizedDescription)")
        }
    }

    /// Every readable layer; unreadable files are skipped (and reported by `load` when asked for directly).
    public func all() -> [AgentLayer] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: storage.annotations.path)) ?? []
        return names.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.compactMap { name in
            try? load(String(name.dropLast(5)))
        }.sorted { $0.createdAt < $1.createdAt }
    }
}
