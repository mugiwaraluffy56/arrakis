import CoreGraphics
import CoreText
import Foundation

/// Renders a model-bound view of a composite: crop, downscale to a size models read well, and number the
/// user's marks in drawing order so spoken references ("this, then this") can be matched to ink.
public enum SketchView {
    /// A numbered mark, in composite pixels.
    public struct Badge: Sendable, Hashable {
        public var number: Int
        public var rect: Rect
        public var isNew: Bool
        public init(number: Int, rect: Rect, isNew: Bool) { self.number = number; self.rect = rect; self.isNew = isNew }
    }

    public struct Output: Sendable {
        public var png: Data
        public var pixelWidth: Int
        public var pixelHeight: Int
        /// Output pixels per composite pixel (1 = full resolution, < 1 = downsampled).
        public var scale: Double
    }

    /// Long side models handle well without their own downscaling.
    public static let defaultMaxDimension = 1600

    public static func render(_ composite: CGImage, crop pixelRect: Rect, maxDimension: Int = defaultMaxDimension,
                              badges: [Badge]) throws -> Output {
        let bounds = Rect(x: 0, y: 0, width: Double(composite.width), height: Double(composite.height))
        guard let r = bounds.intersection(pixelRect), r.width >= 1, r.height >= 1 else {
            throw ArrakisError.invalidImage("region is outside the sketch")
        }
        let crop = CGRect(x: r.x.rounded(.down), y: r.y.rounded(.down), width: r.width.rounded(.up), height: r.height.rounded(.up))
            .intersection(CGRect(x: 0, y: 0, width: composite.width, height: composite.height))
        guard let cropped = composite.cropping(to: crop) else { throw ArrakisError.invalidImage("crop failed") }
        let scale = min(1, Double(max(1, maxDimension)) / Double(max(cropped.width, cropped.height)))
        let w = max(1, Int((Double(cropped.width) * scale).rounded())), h = max(1, Int((Double(cropped.height) * scale).rounded()))

        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ArrakisError.io("cannot create image context")
        }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Top-left origin from here on, like every other coordinate in Arrakis.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        let orange = CGColor(red: 0.98, green: 0.38, blue: 0.15, alpha: 1)
        let gray = CGColor(red: 0.27, green: 0.27, blue: 0.25, alpha: 1)
        for b in badges {
            let m = CGRect(x: (b.rect.x - crop.minX) * scale, y: (b.rect.y - crop.minY) * scale,
                           width: b.rect.width * scale, height: b.rect.height * scale)
            guard m.intersects(CGRect(x: 0, y: 0, width: w, height: h)) else { continue }
            if b.isNew {
                ctx.setStrokeColor(orange)
                ctx.setLineWidth(2)
                ctx.setLineDash(phase: 0, lengths: [6, 4])
                ctx.stroke(m.insetBy(dx: -6, dy: -6))
                ctx.setLineDash(phase: 0, lengths: [])
            }
            // Badge sits just outside the mark's top-left corner, kept inside the image.
            let radius: CGFloat = 12
            let cx = min(max(m.minX - 4, radius + 1), CGFloat(w) - radius - 1)
            let cy = min(max(m.minY - 4, radius + 1), CGFloat(h) - radius - 1)
            ctx.setFillColor(b.isNew ? orange : gray)
            ctx.fillEllipse(in: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2))
            drawNumber(b.number, centeredAt: CGPoint(x: cx, y: cy), in: ctx)
        }

        guard let image = ctx.makeImage() else { throw ArrakisError.io("render failed") }
        return Output(png: try ImageTools.pngData(image), pixelWidth: w, pixelHeight: h, scale: scale)
    }

    private static func drawNumber(_ n: Int, centeredAt p: CGPoint, in ctx: CGContext) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, n >= 100 ? 10 : 13, nil)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font,
                                      kCTForegroundColorAttributeName: CGColor(red: 1, green: 1, blue: 1, alpha: 1)]
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, String(n) as CFString, attrs as CFDictionary))
        let bounds = CTLineGetImageBounds(line, ctx)
        ctx.saveGState()
        // CoreText draws bottom-up; flip back locally around the badge center.
        ctx.translateBy(x: p.x, y: p.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
