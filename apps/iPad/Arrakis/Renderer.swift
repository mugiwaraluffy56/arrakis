import ArrakisCore
import PencilKit
import UIKit

/// Single render path for the model-bound composite (docs/canvas-and-storage.md → Rendering).
enum Renderer {
    static let accent = UIColor.systemRed

    /// Bounds of the non-ink layers (base image, frames, shapes and their labels), or nil when there are none.
    static func layerRect(_ doc: CanvasDocument) -> CGRect? {
        var rects: [CGRect] = doc.shapes.map { cg($0.bounds).insetBy(dx: -20, dy: -20) }
        rects += doc.frames.map { cg($0.rect) }
        rects += labelRects(doc).map { $0.insetBy(dx: -8, dy: -8) }
        if let b = doc.base { rects.append(cg(b.transform.apply(Rect(x: 0, y: 0, width: Double(b.pixelWidth), height: Double(b.pixelHeight))))) }
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    /// Area that holds content, padded, clamped to the canvas. Base image area is always included.
    /// An empty canvas exports a 1024×768 area at its center.
    static func contentRect(_ doc: CanvasDocument, drawing: PKDrawing) -> Rect {
        var u = layerRect(doc)
        if !drawing.strokes.isEmpty { u = u.map { $0.union(drawing.bounds) } ?? drawing.bounds }
        let canvas = CGRect(x: 0, y: 0, width: doc.size.width, height: doc.size.height)
        let empty = CGRect(x: canvas.midX - min(512, canvas.width / 2), y: canvas.midY - min(384, canvas.height / 2),
                           width: min(1024, canvas.width), height: min(768, canvas.height))
        guard var u else { return rect(empty) }
        if doc.base == nil { u = u.insetBy(dx: -32, dy: -32) }
        let clipped = u.intersection(canvas)
        return clipped.isNull || clipped.width < 1 || clipped.height < 1 ? rect(empty) : rect(clipped)
    }

    /// Pixels per point: base image native resolution when present (keeps screenshot text legible),
    /// else 2×, reduced if the output would exceed the pixel cap.
    static func exportScale(_ doc: CanvasDocument, rect: Rect) -> Double {
        var s = 2.0
        if let b = doc.base, b.transform.a > 0 { s = max(s, min(1 / b.transform.a, 4)) }
        let pixels = rect.width * rect.height * s * s
        let cap = Double(ImageLimits.maxPixels) * 0.95
        if pixels > cap { s = (cap / (rect.width * rect.height)).squareRoot() }
        return s
    }

    static func renderPNG(_ doc: CanvasDocument, drawing: PKDrawing, baseImage: UIImage?, exportRect: Rect, scale: Double) -> Data {
        let size = CGSize(width: (exportRect.width * scale).rounded(), height: (exportRect.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        // Render ink as on paper (light), regardless of system dark mode.
        var result = Data()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            result = renderer.pngData { ctx in
                let c = ctx.cgContext
                UIColor.white.setFill()
                c.fill(CGRect(origin: .zero, size: size))
                c.scaleBy(x: scale, y: scale)
                c.translateBy(x: -exportRect.x, y: -exportRect.y)
                if let b = doc.base, let img = baseImage {
                    img.draw(in: cg(b.transform.apply(Rect(x: 0, y: 0, width: Double(b.pixelWidth), height: Double(b.pixelHeight)))))
                }
                drawFrames(doc, in: c, storyboard: doc.isStoryboard)
                drawShapes(doc.shapes, in: c)
                let ink = drawing.image(from: cg(exportRect), scale: scale)
                ink.draw(in: cg(exportRect))
            }
        }
        return result
    }

    static func drawFrames(_ doc: CanvasDocument, in c: CGContext, storyboard: Bool) {
        for f in doc.frames.sorted(by: { $0.order < $1.order }) {
            c.saveGState()
            UIColor.systemGray.setStroke()
            let path = UIBezierPath(rect: cg(f.rect))
            path.lineWidth = 2
            path.setLineDash([8, 6], count: 2, phase: 0)
            path.stroke()
            (frameLabel(f, storyboard: storyboard) as NSString).draw(at: frameLabelOrigin(f), withAttributes: [
                .font: frameFont, .foregroundColor: UIColor.darkGray,
            ])
            c.restoreGState()
        }
    }

    static func drawShapes(_ shapes: [Shape], in c: CGContext) {
        for s in shapes.sorted(by: { $0.z < $1.z }) {
            let color = s.color.flatMap(UIColor.init(hex:)) ?? accent
            color.setStroke()
            color.setFill()
            let a = CGPoint(x: s.from[0], y: s.from[1]), b = CGPoint(x: s.to[0], y: s.to[1])
            switch s.kind {
            case .rectangle:
                let p = UIBezierPath(rect: cg(s.bounds)); p.lineWidth = 3; p.stroke()
            case .line:
                line(a, b, width: 3)
            case .arrow:
                line(a, b, width: 3)
                arrowHead(at: b, from: a, size: 16)
            case .measure:
                line(a, b, width: 2)
                arrowHead(at: b, from: a, size: 10)
                arrowHead(at: a, from: b, size: 10)
                text(measureLabel(s), at: measureLabelOrigin(s), color: color, size: 16, bold: true)
            case .text:
                text(s.text ?? "", at: a, color: color, size: 20, bold: false)
            }
        }
    }

    private static let frameFont = UIFont.systemFont(ofSize: 15, weight: .semibold)

    static func frameLabel(_ f: FrameInfo, storyboard: Bool) -> String {
        var label = storyboard ? "\(f.order + 1). \(f.title)" : f.title
        if storyboard, let ms = f.durationMs { label += "  \(ms) ms\(f.easing.map { " \($0)" } ?? "")" }
        return label
    }

    static func frameLabelOrigin(_ f: FrameInfo) -> CGPoint { CGPoint(x: f.rect.x + 6, y: f.rect.y - 22) }

    static func measureLabel(_ s: Shape) -> String { s.value.map { "\(fmt($0))\(s.unit ?? "")" } ?? "?" }

    static func measureLabelOrigin(_ s: Shape) -> CGPoint {
        CGPoint(x: (s.from[0] + s.to[0]) / 2 + 6, y: (s.from[1] + s.to[1]) / 2 - 22)
    }

    /// Where text labels land when drawn, so the export rect never clips them.
    static func labelRects(_ doc: CanvasDocument) -> [CGRect] {
        func box(_ s: String, at p: CGPoint, font: UIFont) -> CGRect {
            CGRect(origin: p, size: (s as NSString).size(withAttributes: [.font: font]))
        }
        var out = doc.frames.map { box(frameLabel($0, storyboard: doc.isStoryboard), at: frameLabelOrigin($0), font: frameFont) }
        for s in doc.shapes {
            switch s.kind {
            case .measure: out.append(box(measureLabel(s), at: measureLabelOrigin(s), font: .systemFont(ofSize: 16, weight: .bold)))
            case .text: out.append(box(s.text ?? "", at: CGPoint(x: s.from[0], y: s.from[1]), font: .systemFont(ofSize: 20)))
            default: break
            }
        }
        return out
    }

    private static func line(_ a: CGPoint, _ b: CGPoint, width: CGFloat) {
        let p = UIBezierPath(); p.move(to: a); p.addLine(to: b); p.lineWidth = width; p.lineCapStyle = .round; p.stroke()
    }

    private static func arrowHead(at tip: CGPoint, from: CGPoint, size: CGFloat) {
        let angle = atan2(tip.y - from.y, tip.x - from.x)
        let p = UIBezierPath()
        p.move(to: tip)
        p.addLine(to: CGPoint(x: tip.x - size * cos(angle - .pi / 7), y: tip.y - size * sin(angle - .pi / 7)))
        p.addLine(to: CGPoint(x: tip.x - size * cos(angle + .pi / 7), y: tip.y - size * sin(angle + .pi / 7)))
        p.close()
        p.fill()
    }

    private static func text(_ s: String, at p: CGPoint, color: UIColor, size: CGFloat, bold: Bool) {
        (s as NSString).draw(at: p, withAttributes: [
            .font: UIFont.systemFont(ofSize: size, weight: bold ? .bold : .regular), .foregroundColor: color,
        ])
    }

    /// Bounding boxes of ink clusters: strokes whose padded bounds touch are merged (used for DOM anchoring, F08).
    static func inkRegions(_ drawing: PKDrawing, padding: CGFloat = 12) -> [Rect] {
        var clusters: [CGRect] = []
        for stroke in drawing.strokes {
            var r = stroke.renderBounds.insetBy(dx: -padding, dy: -padding)
            var merged = true
            while merged {
                merged = false
                if let i = clusters.firstIndex(where: { $0.intersects(r) }) {
                    r = r.union(clusters.remove(at: i))
                    merged = true
                }
            }
            clusters.append(r)
        }
        return clusters.map { rect($0.insetBy(dx: padding, dy: padding)) }
    }

    static func cg(_ r: Rect) -> CGRect { CGRect(x: r.x, y: r.y, width: r.width, height: r.height) }
    static func rect(_ r: CGRect) -> Rect { Rect(x: r.minX, y: r.minY, width: r.width, height: r.height) }
    static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
}

extension UIColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
