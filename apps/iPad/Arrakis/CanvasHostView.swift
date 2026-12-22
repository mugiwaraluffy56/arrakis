import ArrakisCore
import PencilKit
import SwiftUI
import UIKit

/// Bridges `PKCanvasView` with a dot grid, a locked base image, shapes and frames that zoom with the ink.
struct CanvasHostView: UIViewRepresentable {
    @Binding var doc: CanvasDocument
    let initialDrawing: PKDrawing
    let baseImage: UIImage?
    let fingerDrawing: Bool
    let onDrawingChanged: (PKDrawing) -> Void
    let controller: CanvasController
    /// The agent's marks for this canvas, or nil when there are none or the user hid them.
    let agentLayer: AgentLayer?
    /// App appearance; a change re-runs updateUIView so the dot grid recolors without waiting for a scroll.
    let colorScheme: ColorScheme

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = LayoutAwareCanvasView()
        canvas.onLayout = { [weak coordinator = context.coordinator] c in coordinator?.didLayout(c) }
        // Follows light/dark: PencilKit shows dark inks inverted in dark mode; exports always render light.
        // Transparent: PencilKit's own background would cover the grid and paper views beneath the ink.
        // The paper color is drawn by SwiftUI behind this view.
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawing = initialDrawing
        canvas.delegate = context.coordinator
        canvas.minimumZoomScale = 0.25
        canvas.maximumZoomScale = 6
        canvas.bouncesZoom = true
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.contentSize = CGSize(width: doc.size.width, height: doc.size.height)
        canvas.accessibilityLabel = "Drawing canvas"

        let paper = PaperView(frame: .zero)
        paper.image = baseImage
        paper.doc = doc
        canvas.insertSubview(paper, at: 0)
        context.coordinator.paper = paper
        let grid = DotGridView(frame: .zero)
        canvas.insertSubview(grid, at: 0)
        context.coordinator.grid = grid

        // Above the ink: the agent's marks are pointers, never part of the drawing.
        let agent = AgentLayerView(frame: .zero)
        canvas.addSubview(agent)
        context.coordinator.agent = agent

        let pencil = UIPencilInteraction(delegate: context.coordinator)
        canvas.addInteraction(pencil)

        controller.canvas = canvas
        controller.docSize = CGSize(width: doc.size.width, height: doc.size.height)
        controller.fingerDrawing = fingerDrawing
        controller.applyTool()
        controller.refreshUndo()
        // Viewport restore/fit happens in didLayout, once the view has its real size.
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        canvas.drawingPolicy = fingerDrawing ? .anyInput : .pencilOnly
        if controller.fingerDrawing != fingerDrawing {
            controller.fingerDrawing = fingerDrawing
            controller.applyTool()
        }
        // contentSize is in zoomed points; touching it on every update would fight pinch-zoom.
        let size = CGSize(width: doc.size.width, height: doc.size.height)
        controller.docSize = size
        if context.coordinator.docSize != size {
            context.coordinator.docSize = size
            canvas.contentSize = CGSize(width: size.width * canvas.zoomScale, height: size.height * canvas.zoomScale)
        }
        context.coordinator.paper?.doc = doc
        context.coordinator.paper?.image = baseImage
        context.coordinator.agent?.layerData = agentLayer
        if let agent = context.coordinator.agent { canvas.bringSubviewToFront(agent) }
        context.coordinator.layoutLayers(canvas)
    }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate, UIPencilInteractionDelegate {
        var parent: CanvasHostView
        var docSize: CGSize?
        weak var paper: PaperView?
        weak var grid: DotGridView?
        weak var agent: AgentLayerView?
        private var restored = false
        private var userZoomed = false
        private var lastBounds: CGSize = .zero

        init(_ parent: CanvasHostView) { self.parent = parent }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            parent.onDrawingChanged(canvasView.drawing)
            parent.controller.refreshUndo()
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            CanvasController.center(scrollView)
            parent.controller.zoomScale = scrollView.zoomScale
            layoutLayers(scrollView)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            grid?.follow(scrollView)
            agent?.follow(scrollView)
        }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { userZoomed = true }

        /// Fits or restores the viewport whenever the view's size really changes (first layout, rotation, split view),
        /// until the user takes over by pinching.
        func didLayout(_ canvas: PKCanvasView) {
            let size = canvas.bounds.size
            guard size.width > 1, size.height > 1, size != lastBounds else { return }
            lastBounds = size
            if !restored {
                restoreViewport(canvas)
            } else if !userZoomed {
                parent.controller.zoomToFit(animated: false)
            }
            CanvasController.center(canvas)
            layoutLayers(canvas)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            saveViewport(scrollView)
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { saveViewport(scrollView) }
        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { saveViewport(scrollView) }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { saveViewport(scrollView) }
        }

        /// Apple Pencil double-tap / squeeze-free tap: honors the user's system preference.
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
            switch UIPencilInteraction.preferredTapAction {
            case .switchEraser: parent.controller.toggleEraser()
            case .switchPrevious: parent.controller.switchToPrevious()
            default: break
            }
        }

        func layoutLayers(_ scrollView: UIScrollView) {
            grid?.follow(scrollView)
            agent?.follow(scrollView)
            guard let paper else { return }
            guard let box = Renderer.layerRect(parent.doc)?.insetBy(dx: -2, dy: -2).integral else {
                paper.isHidden = true
                return
            }
            paper.isHidden = false
            let z = scrollView.zoomScale
            if paper.box != box { paper.box = box }
            paper.transform = .identity
            paper.bounds = CGRect(origin: .zero, size: box.size)
            paper.layer.position = CGPoint(x: box.minX * z, y: box.minY * z) // anchorPoint is .zero
            paper.transform = CGAffineTransform(scaleX: z, y: z)
            // shortcut: one backing store capped at 16 MP (~64 MiB) instead of CATiledLayer; very deep zoom on a
            // huge screenshot looks soft. Switch to tiling if that shows up in daily use.
            let wanted = scrollView.traitCollection.displayScale * z
            let cap = (16_000_000 / max(box.width * box.height, 1)).squareRoot()
            let scale = max(0.5, min(wanted, cap))
            if abs(paper.contentScaleFactor - scale) > 0.01 {
                paper.contentScaleFactor = scale
                paper.setNeedsDisplay()
            }
        }

        func restoreViewport(_ canvas: PKCanvasView) {
            guard !restored else { return }
            restored = true
            // A saved viewport is reused only if it shows the content at a usable size (guards against a fit
            // computed during a transition, which once left a 135 pt canvas in the corner).
            let fit = parent.controller.fitTarget()?.zoom
            if let z = parent.doc.zoom, let o = parent.doc.offset, o.count == 2, let fit, z >= fit * 0.5,
               z >= canvas.minimumZoomScale, z <= canvas.maximumZoomScale {
                canvas.zoomScale = z
                CanvasController.center(canvas)
                canvas.contentOffset = CGPoint(x: o[0], y: o[1])
                parent.controller.zoomScale = z
                userZoomed = true
            } else {
                parent.controller.zoomToFit(animated: false)
            }
            layoutLayers(canvas)
        }

        private func saveViewport(_ scrollView: UIScrollView) {
            parent.doc.zoom = scrollView.zoomScale
            parent.doc.offset = [scrollView.contentOffset.x, scrollView.contentOffset.y]
        }
    }
}

/// Reports layout passes so the viewport can be fit once real bounds are known.
final class LayoutAwareCanvasView: PKCanvasView {
    var onLayout: ((PKCanvasView) -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(self)
    }
}

/// Dots that pan and zoom with the canvas. The view only ever covers the visible area (plus one cell),
/// snapped to the grid, so its pattern stays put as you scroll and never needs a huge backing store.
final class DotGridView: UIView {
    private var step: CGFloat = 0
    private var displayScale: CGFloat = 0
    private var style: UIUserInterfaceStyle = .unspecified

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func follow(_ s: UIScrollView) {
        let scale = s.traitCollection.displayScale
        var spacing = Theme.dotSpacing * s.zoomScale
        // Keep dots readable: double the spacing when zoomed out, halve it when zoomed far in.
        while spacing < 14 { spacing *= 2 }
        while spacing > 44 { spacing /= 2 }
        // Whole device pixels per cell, so the pattern doesn't drift across the screen.
        let step = max(1, (spacing * scale).rounded()) / scale
        let traits = s.traitCollection
        let style = traits.userInterfaceStyle
        if step != self.step || scale != displayScale || style != self.style {
            self.step = step
            displayScale = scale
            self.style = style
            let dot = Theme.dotUI.resolvedColor(with: traits)
            backgroundColor = UIColor(patternImage: Self.tile(step: step, scale: scale, dot: dot))
        }
        let visible = s.bounds
        let origin = CGPoint(x: (visible.minX / step).rounded(.down) * step, y: (visible.minY / step).rounded(.down) * step)
        let size = CGSize(width: ((visible.width / step).rounded(.up) + 1) * step,
                          height: ((visible.height / step).rounded(.up) + 1) * step)
        let frame = CGRect(origin: origin, size: size)
        if self.frame != frame { self.frame = frame }
    }

    private static func tile(step: CGFloat, scale: CGFloat, dot: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: step, height: step), format: format).image { _ in
            dot.setFill()
            UIBezierPath(ovalIn: CGRect(x: step / 2 - 1.05, y: step / 2 - 1.05, width: 2.1, height: 2.1)).fill()
        }
    }
}

/// The agent's annotations (`draw_on_canvas`), drawn above the ink at a constant on-screen size. Like the dot grid it
/// only covers the visible area and redraws as the canvas moves, so labels stay readable at any zoom.
final class AgentLayerView: UIView {
    var layerData: AgentLayer? { didSet { if oldValue != layerData { isHidden = layerData == nil; setNeedsDisplay() } } }
    private var zoom: CGFloat = 1

    static let agentColor = UIColor(red: 0.18, green: 0.42, blue: 1, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        isHidden = true
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func follow(_ s: UIScrollView) {
        let frame = s.bounds
        if self.frame != frame || zoom != s.zoomScale {
            self.frame = frame
            zoom = s.zoomScale
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let layer = layerData, let c = UIGraphicsGetCurrentContext() else { return }
        let z = zoom, origin = frame.origin
        func pt(_ p: [Double]) -> CGPoint { CGPoint(x: p[0] * z - origin.x, y: p[1] * z - origin.y) }
        c.setLineCap(.round)
        c.setLineJoin(.round)
        for m in layer.marks {
            let color = m.color.flatMap(Self.color(hex:)) ?? Self.agentColor
            let a = pt(m.from), b = pt(m.end)
            let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            c.setStrokeColor(color.cgColor)
            c.setLineWidth(2.5)
            switch m.kind {
            case .rectangle:
                c.setFillColor(color.withAlphaComponent(0.08).cgColor)
                c.addPath(UIBezierPath(roundedRect: box, cornerRadius: 4).cgPath)
                c.drawPath(using: .fillStroke)
            case .ellipse:
                c.setFillColor(color.withAlphaComponent(0.08).cgColor)
                c.addEllipse(in: box)
                c.drawPath(using: .fillStroke)
            case .line, .arrow:
                c.move(to: a)
                c.addLine(to: b)
                c.strokePath()
                if m.kind == .arrow, hypot(b.x - a.x, b.y - a.y) > 1 {
                    let angle = atan2(b.y - a.y, b.x - a.x), head: CGFloat = 14
                    c.setFillColor(color.cgColor)
                    c.move(to: b)
                    c.addLine(to: CGPoint(x: b.x - head * cos(angle - .pi / 7), y: b.y - head * sin(angle - .pi / 7)))
                    c.addLine(to: CGPoint(x: b.x - head * cos(angle + .pi / 7), y: b.y - head * sin(angle + .pi / 7)))
                    c.closePath()
                    c.fillPath()
                }
            case .text:
                break
            }
            if let text = m.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                // Text marks sit at `from`; captions next to the mark's end (arrow tip, shape corner).
                let at = m.kind == .text ? a : CGPoint(x: b.x + 8, y: b.y + 6)
                Self.label(text, at: at, color: color, in: c)
            }
        }
    }

    private static func label(_ text: String, at p: CGPoint, color: UIColor, in c: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [.font: (UIFont(name: "DMSans-Bold", size: 14) ?? .systemFont(ofSize: 14, weight: .semibold)), .foregroundColor: UIColor.white]
        let s = NSAttributedString(string: text, attributes: attrs)
        let size = s.boundingRect(with: CGSize(width: 280, height: 400), options: [.usesLineFragmentOrigin], context: nil).size
        let pill = CGRect(x: p.x, y: p.y, width: ceil(size.width) + 16, height: ceil(size.height) + 10)
        c.setFillColor(color.cgColor)
        c.addPath(UIBezierPath(roundedRect: pill, cornerRadius: 8).cgPath)
        c.fillPath()
        UIGraphicsPushContext(c)
        s.draw(with: pill.insetBy(dx: 8, dy: 5), options: [.usesLineFragmentOrigin], context: nil)
        UIGraphicsPopContext()
    }

    static func color(hex: String) -> UIColor? {
        guard AgentLayer.isHexColor(hex), let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return UIColor(red: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}

/// Base image, frames and shapes, drawn beneath the PencilKit ink. Covers only the area they occupy (`box`,
/// in canvas points) so a screenshot stays sharp however big the canvas grows.
final class PaperView: UIView {
    var image: UIImage? { didSet { if oldValue !== image { setNeedsDisplay() } } }
    var doc: CanvasDocument? { didSet { if oldValue != doc { setNeedsDisplay() } } }
    var box: CGRect = .zero { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        layer.anchorPoint = .zero
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext(), let doc else { return }
        c.translateBy(x: -box.minX, y: -box.minY)
        if let b = doc.base, let image {
            let r = Renderer.cg(b.transform.apply(Rect(x: 0, y: 0, width: Double(b.pixelWidth), height: Double(b.pixelHeight))))
            UIColor.white.setFill()
            c.fill(r)
            image.draw(in: r)
        }
        Renderer.drawFrames(doc, in: c, storyboard: doc.isStoryboard)
        Renderer.drawShapes(doc.shapes, in: c)
    }
}

enum DrawTool: String, CaseIterable, Identifiable {
    case pencil, marker, eraser, lasso, pan
    var id: String { rawValue }

    var title: String {
        switch self {
        case .pencil: "Pencil"
        case .marker: "Marker"
        case .eraser: "Eraser"
        case .lasso: "Lasso"
        case .pan: "Pan"
        }
    }

    var symbol: String {
        switch self {
        case .pencil: "pencil.tip"
        case .marker: "highlighter"
        case .eraser: "eraser"
        case .lasso: "lasso"
        case .pan: "hand.raised"
        }
    }
}

/// Imperative handle the SwiftUI screen uses for tools, undo/redo, zoom and frame edits (shared undo stack with ink).
@MainActor
@Observable
final class CanvasController {
    @ObservationIgnored weak var canvas: PKCanvasView?
    /// Canvas size in points. Never derived from `contentSize / zoomScale`, which drifts.
    @ObservationIgnored var docSize: CGSize = .zero
    @ObservationIgnored var mutate: ((inout CanvasDocument) -> Void) -> Void = { _ in }
    /// Area to fit (canvas points), or nil when the canvas is empty.
    @ObservationIgnored var contentRect: () -> CGRect? = { nil }
    @ObservationIgnored var fingerDrawing = false

    private(set) var canUndo = false
    private(set) var canRedo = false
    var zoomScale: CGFloat = 1
    private(set) var tool: DrawTool = .pencil
    private var previousTool: DrawTool = .pencil
    private var previousInk: DrawTool = .pencil
    /// Ink color and per-tool widths are remembered across canvases and launches.
    var color: UIColor = CanvasController.savedColor() {
        didSet { UserDefaults.standard.set(Self.hex(color), forKey: "inkColor"); resumeInk() }
    }
    var pencilWidth: CGFloat = CanvasController.savedWidth("pencilWidth", default: 3, type: .pen) {
        didSet { UserDefaults.standard.set(Double(pencilWidth), forKey: "pencilWidth"); applyTool() }
    }
    var markerWidth: CGFloat = CanvasController.savedWidth("markerWidth", default: 16, type: .marker) {
        didSet { UserDefaults.standard.set(Double(markerWidth), forKey: "markerWidth"); applyTool() }
    }

    /// The tool whose width the width control edits: the active ink tool, else the last one used.
    var inkTool: DrawTool { tool == .marker || tool == .pencil ? tool : previousInk }

    func select(_ t: DrawTool) {
        guard t != tool else { return }
        previousTool = tool
        tool = t
        if t == .pencil || t == .marker { previousInk = t }
        applyTool()
    }

    func toggleEraser() { select(tool == .eraser ? previousTool : .eraser) }
    func switchToPrevious() { select(previousTool) }

    /// Picking a color switches back to the last ink tool, as on paper.
    private func resumeInk() {
        if tool == .pencil || tool == .marker { applyTool() } else { select(previousInk) }
    }

    func applyTool() {
        guard let canvas else { return }
        switch tool {
        case .pencil: canvas.tool = PKInkingTool(.pen, color: color, width: Self.clamp(pencilWidth, .pen))
        case .marker: canvas.tool = PKInkingTool(.marker, color: color, width: Self.clamp(markerWidth, .marker))
        case .eraser: canvas.tool = PKEraserTool(.vector)
        case .lasso: canvas.tool = PKLassoTool()
        case .pan: break
        }
        canvas.drawingGestureRecognizer.isEnabled = tool != .pan
        // Pan tool: one finger (or Pencil) pans. Finger drawing: one finger draws, two pan.
        canvas.panGestureRecognizer.minimumNumberOfTouches = tool == .pan || !fingerDrawing ? 1 : 2
    }

    static func clamp(_ w: CGFloat, _ type: PKInkingTool.InkType) -> CGFloat {
        min(max(w, type.validWidthRange.lowerBound), type.validWidthRange.upperBound)
    }

    private static func savedWidth(_ key: String, default d: CGFloat, type: PKInkingTool.InkType) -> CGFloat {
        let v = UserDefaults.standard.double(forKey: key)
        return clamp(v > 0 ? CGFloat(v) : d, type)
    }

    private static func savedColor() -> UIColor {
        guard let s = UserDefaults.standard.string(forKey: "inkColor"), let v = UInt32(s, radix: 16) else {
            return UIColor(red: 0x22 / 255, green: 0x22 / 255, blue: 0x1f / 255, alpha: 1)
        }
        return UIColor(red: CGFloat(v >> 24 & 0xff) / 255, green: CGFloat(v >> 16 & 0xff) / 255,
                       blue: CGFloat(v >> 8 & 0xff) / 255, alpha: CGFloat(v & 0xff) / 255)
    }

    private static func hex(_ c: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        let v = [r, g, b, a].reduce(UInt32(0)) { $0 << 8 | UInt32((min(max($1, 0), 1) * 255).rounded()) }
        return String(v, radix: 16)
    }

    /// Grows the canvas. Room added on the left/top moves ink and layers by (dx, dy) and scrolls by the same
    /// amount, so nothing moves on screen.
    func grow(dx: Double, dy: Double, to size: CanvasSize) {
        guard let canvas else { return }
        let z = canvas.zoomScale, offset = canvas.contentOffset
        mutate { d in
            d.shift(dx: dx, dy: dy)
            d.size = size
        }
        docSize = CGSize(width: size.width, height: size.height)
        canvas.contentSize = CGSize(width: size.width * z, height: size.height * z)
        guard dx != 0 || dy != 0 else { return }
        canvas.drawing = canvas.drawing.transformed(using: CGAffineTransform(translationX: dx, y: dy))
        canvas.contentOffset = CGPoint(x: offset.x + dx * z, y: offset.y + dy * z)
        // shortcut: undo steps recorded before the shift point at the old positions, so they are dropped.
        // Rare (only after drawing ~2500 pt up or left); keep them by translating undo entries if that bites.
        canvas.undoManager?.removeAllActions()
        refreshUndo()
    }

    func undo() { canvas?.undoManager?.undo(); refreshUndo() }
    func redo() { canvas?.undoManager?.redo(); refreshUndo() }

    func refreshUndo() {
        canUndo = canvas?.undoManager?.canUndo ?? false
        canRedo = canvas?.undoManager?.canRedo ?? false
    }

    /// Zoom and center (canvas points) that show all content, or 100% at the canvas center when empty.
    func fitTarget() -> (zoom: CGFloat, center: CGPoint)? {
        guard let canvas else { return nil }
        let bounds = canvas.bounds.inset(by: canvas.safeAreaInsets)
        guard docSize.width > 0, docSize.height > 0, bounds.width > 1, bounds.height > 1 else { return nil }
        guard let r = contentRect(), r.width > 0, r.height > 0 else {
            return (1, CGPoint(x: docSize.width / 2, y: docSize.height / 2))
        }
        // 0.8 leaves room for the floating controls; never blow a small sketch up past 200%.
        let z = min(bounds.width / r.width, bounds.height / r.height) * 0.8
        return (max(canvas.minimumZoomScale, min(z, 2)), CGPoint(x: r.midX, y: r.midY))
    }

    func zoomToFit(animated: Bool = true) {
        guard let canvas, let t = fitTarget() else { return }
        canvas.setZoomScale(t.zoom, animated: false)
        Self.center(canvas)
        scroll(canvas, toCenter: t.center, animated: animated)
        zoomScale = canvas.zoomScale
    }

    /// What the user sees right now, in canvas points (clipped to the canvas), or nil before layout.
    func visibleRect() -> Rect? {
        guard let canvas, canvas.zoomScale > 0, docSize != .zero else { return nil }
        let z = canvas.zoomScale
        let seen = CGRect(x: canvas.contentOffset.x / z, y: canvas.contentOffset.y / z,
                          width: canvas.bounds.width / z, height: canvas.bounds.height / z)
            .intersection(CGRect(origin: .zero, size: docSize))
        guard !seen.isNull, seen.width >= 1, seen.height >= 1 else { return nil }
        return Rect(x: seen.minX.rounded(), y: seen.minY.rounded(), width: seen.width.rounded(), height: seen.height.rounded())
    }

    /// Steps zoom by `factor`, keeping the middle of the screen in place.
    func zoom(by factor: CGFloat) {
        guard let canvas else { return }
        let z = canvas.zoomScale
        let mid = CGPoint(x: (canvas.contentOffset.x + canvas.bounds.width / 2) / z,
                          y: (canvas.contentOffset.y + canvas.bounds.height / 2) / z)
        let target = max(canvas.minimumZoomScale, min(z * factor, canvas.maximumZoomScale))
        canvas.setZoomScale(target, animated: false)
        Self.center(canvas)
        scroll(canvas, toCenter: mid, animated: false)
        zoomScale = canvas.zoomScale
    }

    private func scroll(_ canvas: UIScrollView, toCenter p: CGPoint, animated: Bool) {
        let z = canvas.zoomScale, b = canvas.bounds.size, inset = canvas.adjustedContentInset
        let minX = -inset.left, maxX = max(minX, canvas.contentSize.width - b.width + inset.right)
        let minY = -inset.top, maxY = max(minY, canvas.contentSize.height - b.height + inset.bottom)
        let o = CGPoint(x: min(max(p.x * z - b.width / 2, minX), maxX), y: min(max(p.y * z - b.height / 2, minY), maxY))
        canvas.setContentOffset(o, animated: animated)
    }

    /// Centers content smaller than the viewport with insets; offsets alone are reset by UIScrollView.
    static func center(_ s: UIScrollView) {
        let visible = s.bounds.inset(by: s.safeAreaInsets).size
        let dx = max(0, (visible.width - s.contentSize.width) / 2)
        let dy = max(0, (visible.height - s.contentSize.height) / 2)
        let inset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
        if s.contentInset != inset { s.contentInset = inset }
    }

    func removeShape(_ id: String) {
        var removed: ArrakisCore.Shape?
        mutate { d in
            if let i = d.shapes.firstIndex(where: { $0.id == id }) { removed = d.shapes.remove(at: i) }
        }
        if let removed {
            canvas?.undoManager?.registerUndo(withTarget: self) { c in MainActor.assumeIsolated { c.addShape(removed) } }
        }
        refreshUndo()
    }

    func addShape(_ s: ArrakisCore.Shape) {
        mutate { $0.shapes.append(s) }
        canvas?.undoManager?.registerUndo(withTarget: self) { c in MainActor.assumeIsolated { c.removeShape(s.id) } }
        refreshUndo()
    }

    func addFrame(_ f: FrameInfo) {
        mutate { $0.frames.append(f) }
        canvas?.undoManager?.registerUndo(withTarget: self) { c in MainActor.assumeIsolated { c.removeFrame(f.id) } }
        refreshUndo()
    }

    func removeFrame(_ id: String) {
        var removed: FrameInfo?
        mutate { d in
            if let i = d.frames.firstIndex(where: { $0.id == id }) { removed = d.frames.remove(at: i) }
        }
        if let removed {
            canvas?.undoManager?.registerUndo(withTarget: self) { c in MainActor.assumeIsolated { c.addFrame(removed) } }
        }
        refreshUndo()
    }
}
