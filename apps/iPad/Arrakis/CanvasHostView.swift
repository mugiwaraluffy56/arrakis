import ArrakisCore
import PencilKit
import SwiftUI
import UIKit

/// Bridges `PKCanvasView` with a locked base image, vector shapes and frames that zoom with the ink.
struct CanvasHostView: UIViewRepresentable {
    @Binding var doc: CanvasDocument
    let initialDrawing: PKDrawing
    let baseImage: UIImage?
    let fingerDrawing: Bool
    let onDrawingChanged: (PKDrawing) -> Void
    let controller: CanvasController

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = LayoutAwareCanvasView()
        canvas.onLayout = { [weak coordinator = context.coordinator] c in coordinator?.didLayout(c) }
        canvas.overrideUserInterfaceStyle = .light // paper is white; ink renders as on paper
        // Transparent: the white PaperView underneath must never be covered by PencilKit's own background.
        // The gray workspace around the paper is drawn by SwiftUI behind this view.
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawing = initialDrawing
        canvas.delegate = context.coordinator
        canvas.minimumZoomScale = 0.1
        canvas.maximumZoomScale = 6
        canvas.bouncesZoom = true
        canvas.contentSize = CGSize(width: doc.size.width, height: doc.size.height)
        canvas.accessibilityLabel = "Drawing canvas"

        let paper = PaperView(frame: CGRect(origin: .zero, size: canvas.contentSize))
        paper.image = baseImage
        paper.doc = doc
        canvas.insertSubview(paper, at: 0)
        context.coordinator.paper = paper

        let picker = PKToolPicker()
        picker.addObserver(canvas)
        picker.setVisible(true, forFirstResponder: canvas)
        context.coordinator.toolPicker = picker
        controller.canvas = canvas
        controller.toolPicker = picker
        controller.docSize = CGSize(width: doc.size.width, height: doc.size.height)
        DispatchQueue.main.async { canvas.becomeFirstResponder() }
        // Viewport restore/fit happens in didLayout, once the view has its real size.
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        canvas.drawingPolicy = fingerDrawing ? .anyInput : .pencilOnly
        // With finger drawing one finger draws; pan/zoom with two.
        canvas.panGestureRecognizer.minimumNumberOfTouches = fingerDrawing ? 2 : 1
        // contentSize is in zoomed points; touching it on every update would fight pinch-zoom.
        let size = CGSize(width: doc.size.width, height: doc.size.height)
        controller.docSize = size
        if context.coordinator.docSize != size {
            context.coordinator.docSize = size
            canvas.contentSize = CGSize(width: size.width * canvas.zoomScale, height: size.height * canvas.zoomScale)
        }
        context.coordinator.paper?.doc = doc
        context.coordinator.paper?.image = baseImage
        context.coordinator.layoutPaper(canvas)
    }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: CanvasHostView
        var docSize: CGSize?
        weak var paper: PaperView?
        var toolPicker: PKToolPicker?
        private var restored = false
        private var userZoomed = false
        private var lastBounds: CGSize = .zero

        init(_ parent: CanvasHostView) { self.parent = parent }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            parent.onDrawingChanged(canvasView.drawing)
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            CanvasController.center(scrollView)
            layoutPaper(scrollView)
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
                parent.controller.zoomToFit()
            }
            CanvasController.center(canvas)
            layoutPaper(canvas)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            saveViewport(scrollView)
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { saveViewport(scrollView) }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { saveViewport(scrollView) }
        }

        func layoutPaper(_ scrollView: UIScrollView) {
            guard let paper else { return }
            let z = scrollView.zoomScale
            let w = parent.doc.size.width, h = parent.doc.size.height
            paper.bounds = CGRect(x: 0, y: 0, width: w, height: h)
            paper.layer.position = .zero // anchorPoint is .zero, so this pins the top-left
            paper.transform = CGAffineTransform(scaleX: z, y: z)
            // shortcut: one backing store capped at 16 MP (~64 MiB) instead of CATiledLayer; very deep zoom on
            // huge canvases looks soft. Switch to tiling if that shows up in daily use.
            let wanted = scrollView.traitCollection.displayScale * z
            let cap = (16_000_000 / max(w * h, 1)).squareRoot()
            let scale = max(0.5, min(wanted, cap))
            if abs(paper.contentScaleFactor - scale) > 0.01 {
                paper.contentScaleFactor = scale
                paper.setNeedsDisplay()
            }
        }

        func restoreViewport(_ canvas: PKCanvasView) {
            guard !restored else { return }
            restored = true
            // A saved viewport is reused only if it shows the canvas at a usable size (guards against a fit
            // computed during a transition, which once left a 135 pt canvas in the corner).
            let fit = CanvasController.fitZoom(canvas, docSize: CGSize(width: parent.doc.size.width, height: parent.doc.size.height))
            if let z = parent.doc.zoom, let o = parent.doc.offset, o.count == 2, let fit, z >= fit * 0.5 {
                canvas.zoomScale = z
                CanvasController.center(canvas)
                canvas.contentOffset = CGPoint(x: o[0], y: o[1])
                userZoomed = true
            } else {
                parent.controller.zoomToFit()
            }
            layoutPaper(canvas)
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

/// Paper, base image, frames and shapes, drawn beneath the PencilKit ink at canvas-point scale.
final class PaperView: UIView {
    var image: UIImage? { didSet { if oldValue !== image { setNeedsDisplay() } } }
    var doc: CanvasDocument? { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .white
        contentMode = .redraw
        layer.anchorPoint = .zero
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext(), let doc else { return }
        UIColor.white.setFill()
        c.fill(bounds)
        if let b = doc.base, let image {
            image.draw(in: Renderer.cg(b.transform.apply(Rect(x: 0, y: 0, width: Double(b.pixelWidth), height: Double(b.pixelHeight)))))
        }
        Renderer.drawFrames(doc, in: c, storyboard: doc.isStoryboard)
        Renderer.drawShapes(doc.shapes, in: c)
    }
}

/// Imperative handle the SwiftUI screen uses for undo/redo, zoom and shape edits (shared undo stack with ink).
@MainActor
final class CanvasController {
    weak var canvas: PKCanvasView?
    var toolPicker: PKToolPicker?
    /// Canvas size in points. Fit uses this, never `contentSize / zoomScale`, which drifts and
    /// once shrank a canvas to the 0.1 minimum zoom.
    var docSize: CGSize = .zero
    var mutate: ((inout CanvasDocument) -> Void) -> Void = { _ in }

    func undo() { canvas?.undoManager?.undo() }
    func redo() { canvas?.undoManager?.redo() }
    var canUndo: Bool { canvas?.undoManager?.canUndo ?? false }

    func zoomToFit() {
        guard let canvas else { return }
        guard let z = Self.fitZoom(canvas, docSize: docSize) else { return }
        canvas.setZoomScale(max(canvas.minimumZoomScale, min(z, canvas.maximumZoomScale)), animated: false)
        Self.center(canvas)
        canvas.contentOffset = CGPoint(x: -canvas.contentInset.left, y: -canvas.contentInset.top)
    }

    /// Zoom that fits the whole canvas in the visible area, or nil before the view has a size.
    static func fitZoom(_ canvas: UIScrollView, docSize: CGSize) -> CGFloat? {
        let bounds = canvas.bounds.inset(by: canvas.safeAreaInsets)
        guard docSize.width > 0, docSize.height > 0, bounds.width > 1, bounds.height > 1 else { return nil }
        return min(bounds.width / docSize.width, bounds.height / docSize.height) * 0.95
    }

    /// Centers content smaller than the viewport with insets; offsets alone are reset by UIScrollView.
    static func center(_ s: UIScrollView) {
        let visible = s.bounds.inset(by: s.safeAreaInsets).size
        let dx = max(0, (visible.width - s.contentSize.width) / 2)
        let dy = max(0, (visible.height - s.contentSize.height) / 2)
        let inset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
        if s.contentInset != inset { s.contentInset = inset }
    }

    func addShape(_ s: ArrakisCore.Shape) {
        mutate { $0.shapes.append(s) }
        canvas?.undoManager?.registerUndo(withTarget: self) { c in
            MainActor.assumeIsolated { c.removeShape(s.id) }
        }
        canvas?.undoManager?.setActionName("Add \(s.kind.rawValue)")
    }

    func removeShape(_ id: String) {
        var removed: ArrakisCore.Shape?
        mutate { d in
            if let i = d.shapes.firstIndex(where: { $0.id == id }) { removed = d.shapes.remove(at: i) }
        }
        if let removed {
            canvas?.undoManager?.registerUndo(withTarget: self) { c in MainActor.assumeIsolated { c.addShape(removed) } }
        }
    }

    func addFrame(_ f: FrameInfo) {
        mutate { $0.frames.append(f) }
        canvas?.undoManager?.registerUndo(withTarget: self) { c in MainActor.assumeIsolated { c.removeFrame(f.id) } }
    }

    func removeFrame(_ id: String) {
        var removed: FrameInfo?
        mutate { d in
            if let i = d.frames.firstIndex(where: { $0.id == id }) { removed = d.frames.remove(at: i) }
        }
        if let removed {
            canvas?.undoManager?.registerUndo(withTarget: self) { c in MainActor.assumeIsolated { c.addFrame(removed) } }
        }
    }
}
