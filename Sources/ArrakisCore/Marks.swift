import Foundation

/// A group of strokes drawn together: one gesture the user is likely referring to ("this", "move it here").
public struct Mark: Sendable, Hashable {
    /// 1-based position in drawing order across the whole canvas.
    public var number: Int
    /// Canvas points.
    public var bounds: Rect
    public var start: Date
    public var end: Date
    public var strokeCount: Int
    /// Drawn after the reader's previous look at this canvas.
    public var isNew: Bool
}

public enum Marks {
    /// Groups strokes into marks: consecutive strokes join a mark when drawn within `maxGap` seconds of it and
    /// within `maxDistance` points of it. New and already-seen strokes never share a mark.
    public static func group(_ strokes: [StrokeInfo], newSince: Date?, maxGap: TimeInterval = 2.0,
                             maxDistance: Double = 250) -> [Mark] {
        let sorted = strokes.sorted { $0.createdAt < $1.createdAt }
        var marks: [Mark] = []
        for s in sorted {
            let isNew = newSince.map { s.createdAt > $0 } ?? false
            if var last = marks.last, last.isNew == isNew,
               s.createdAt.timeIntervalSince(last.end) <= maxGap,
               last.bounds.distance(to: s.bounds) <= maxDistance {
                last.bounds = last.bounds.union(s.bounds)
                last.end = max(last.end, s.createdAt)
                last.strokeCount += 1
                marks[marks.count - 1] = last
            } else {
                marks.append(Mark(number: marks.count + 1, bounds: s.bounds, start: s.createdAt, end: s.createdAt,
                                  strokeCount: 1, isNew: isNew))
            }
        }
        return marks
    }

    /// Merges rects closer than `gap` into clusters (spatially separate areas of the canvas), largest first.
    public static func clusters(_ rects: [Rect], gap: Double) -> [Rect] {
        var out = rects.filter { $0.width >= 0 && $0.height >= 0 }
        var merged = true
        while merged {
            merged = false
            outer: for i in out.indices {
                for j in out.indices where j > i && out[i].distance(to: out[j]) < gap {
                    out[i] = out[i].union(out[j])
                    out.remove(at: j)
                    merged = true
                    break outer
                }
            }
        }
        return out.sorted { $0.area > $1.area }
    }
}
