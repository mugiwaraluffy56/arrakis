import Foundation

/// Maps annotation regions on a review canvas to DOM elements captured with the screenshot (F08).
public struct ElementCandidate: Codable, Sendable, Hashable {
    public var selector: String
    public var label: String?
    public var testId: String?
    /// Element rect in page CSS pixels.
    public var rect: Rect
    /// Fraction of the annotation region covered by the element (0–1).
    public var coverage: Double
    /// Fraction of the element covered by the annotation region (0–1).
    public var elementCoverage: Double
}

public struct RegionMatch: Codable, Sendable, Hashable {
    /// Annotation region in page CSS pixels.
    public var region: Rect
    public var candidates: [ElementCandidate]
    /// True when no single candidate clearly wins; the agent should ask or verify.
    public var ambiguous: Bool
}

public enum ElementMatcher {
    /// Canvas points → page CSS pixels, or nil when the capture lacks the data to map reliably.
    public static func canvasToPage(base: BaseImageInfo) -> Affine? {
        guard let capture = base.capture, let dpr = capture.dpr, dpr > 0,
              let toPixels = base.transform.inverted() else { return nil }
        // Viewport screenshots start at the scroll offset; full-page screenshots start at the page origin.
        let scroll = (capture.fullPage ?? false) ? [0.0, 0.0] : (capture.scroll ?? [0, 0])
        let sx = scroll.count == 2 ? scroll[0] : 0, sy = scroll.count == 2 ? scroll[1] : 0
        // pixel → CSS: divide by dpr, add scroll.
        let pxToPage = Affine(a: 1 / dpr, b: 0, c: 0, d: 1 / dpr, tx: sx, ty: sy)
        return compose(toPixels, then: pxToPage)
    }

    /// `then ∘ first`.
    public static func compose(_ first: Affine, then: Affine) -> Affine {
        Affine(a: then.a * first.a + then.c * first.b,
               b: then.b * first.a + then.d * first.b,
               c: then.a * first.c + then.c * first.d,
               d: then.b * first.c + then.d * first.d,
               tx: then.a * first.tx + then.c * first.ty + then.tx,
               ty: then.b * first.tx + then.d * first.ty + then.ty)
    }

    public static func match(regions: [Rect], base: BaseImageInfo, maxCandidates: Int = 3) -> [RegionMatch] {
        guard let elements = base.elements, !elements.isEmpty, let map = canvasToPage(base: base) else { return [] }
        return regions.map { canvasRegion in
            let region = map.apply(canvasRegion)
            var scored: [ElementCandidate] = []
            for el in elements where el.rect.area > 0 {
                guard let overlap = region.intersection(el.rect) else { continue }
                let coverage = region.area > 0 ? overlap.area / region.area : 0
                let elementCoverage = overlap.area / el.rect.area
                guard coverage >= 0.05 || elementCoverage >= 0.5 else { continue }
                scored.append(ElementCandidate(selector: el.selector, label: el.label, testId: el.testId,
                                               rect: el.rect, coverage: coverage, elementCoverage: elementCoverage))
            }
            // Prefer the element that best matches the circled area in both directions; smaller wins ties
            // so a circle around a button picks the button, not the page wrapper.
            scored.sort {
                let s0 = score($0), s1 = score($1)
                return s0 != s1 ? s0 > s1 : $0.rect.area < $1.rect.area
            }
            let top = Array(scored.prefix(maxCandidates))
            let ambiguous: Bool
            if top.isEmpty {
                ambiguous = true
            } else if top.count == 1 {
                ambiguous = score(top[0]) < 0.3
            } else {
                ambiguous = score(top[0]) < 0.3 || score(top[0]) - score(top[1]) < 0.1
            }
            return RegionMatch(region: region, candidates: top, ambiguous: ambiguous)
        }
    }

    public static func score(_ c: ElementCandidate) -> Double {
        // Harmonic-style balance: big containers have low elementCoverage, tiny children low coverage.
        let a = c.coverage, b = c.elementCoverage
        return a + b > 0 ? 2 * a * b / (a + b) : 0
    }
}
