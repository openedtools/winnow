import AppKit
import SwiftUI

/// Keeps the document centered when it's smaller than the viewport.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let doc = documentView else { return rect }
        if rect.width > doc.frame.width { rect.origin.x = doc.frame.minX - (rect.width - doc.frame.width) / 2 }
        if rect.height > doc.frame.height { rect.origin.y = doc.frame.minY - (rect.height - doc.frame.height) / 2 }
        return rect
    }
}

/// Layer-backed image: the CGImage is the layer's contents, so swapping photos is instant
/// and zooming is done by the GPU.
final class ImageDocView: NSView {
    var image: CGImage? { didSet { layer?.contents = image } }

    override var wantsUpdateLayer: Bool { true }
    override func makeBackingLayer() -> CALayer {
        let l = CALayer()
        l.contentsGravity = .resize
        l.minificationFilter = .trilinear
        l.magnificationFilter = .linear
        return l
    }
    override func updateLayer() { layer?.contents = image }

    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDragged(with event: NSEvent) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        var origin = clip.bounds.origin
        origin.x -= event.deltaX / scroll.magnification
        origin.y += event.deltaY / scroll.magnification
        clip.setBoundsOrigin(clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    override func resetCursorRects() {
        if let s = enclosingScrollView, s.magnification > 0, s.isZoomedIn { addCursorRect(visibleRect, cursor: .openHand) }
    }
}

final class LoupeScrollView: NSScrollView {
    let doc = ImageDocView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    private(set) var fitMode = true
    private var fitScale: CGFloat = 1

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = CenteringClipView()
        documentView = doc
        drawsBackground = true
        backgroundColor = NSColor(white: 0.055, alpha: 1)
        hasHorizontalScroller = false
        hasVerticalScroller = false
        allowsMagnification = true
        maxMagnification = 8
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
    }
    required init?(coder: NSCoder) { fatalError() }

    var actualScale: CGFloat { 1 / (window?.backingScaleFactor ?? 2) }

    /// Show `image`; `logicalSize` is the true pixel size of the photo (the preview may be smaller).
    func show(_ image: CGImage, logicalSize: CGSize?, zoomed: Bool) {
        var size = logicalSize ?? .zero
        if size.width < 1 || size.height < 1 { size = CGSize(width: image.width, height: image.height) }
        if doc.frame.size != size { doc.frame = NSRect(origin: .zero, size: size) }
        doc.image = image
        apply(zoomed: zoomed, point: nil)
    }

    func apply(zoomed: Bool, point: NSPoint?) {
        updateFitScale()
        if zoomed {
            fitMode = false
            let center = point ?? NSPoint(x: doc.frame.midX, y: doc.frame.midY)
            setMagnification(max(actualScale, minMagnification), centeredAt: center)
        } else {
            fitMode = true
            setMagnification(fitScale, centeredAt: NSPoint(x: doc.frame.midX, y: doc.frame.midY))
        }
        window?.invalidateCursorRects(for: doc)
    }

    private func updateFitScale() {
        let vs = bounds.size
        guard doc.frame.width > 0, doc.frame.height > 0, vs.width > 0, vs.height > 0 else { return }
        fitScale = min(vs.width / doc.frame.width, vs.height / doc.frame.height)
        minMagnification = min(fitScale, actualScale)
    }

    override func layout() {
        super.layout()
        if fitMode { updateFitScale(); setMagnification(fitScale, centeredAt: NSPoint(x: doc.frame.midX, y: doc.frame.midY)) }
    }

    /// Where the pointer is, in document coordinates (for "zoom to where I'm looking").
    func pointerInDocument() -> NSPoint? {
        guard let window else { return nil }
        let p = doc.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return doc.bounds.contains(p) ? p : nil
    }

    override func scrollWheel(with event: NSEvent) {
        if fitMode { return }                                   // nothing to scroll when fitted
        super.scrollWheel(with: event)
    }
}

extension NSScrollView {
    var isZoomedIn: Bool { (self as? LoupeScrollView).map { !$0.fitMode } ?? false }
}

/// Bridges the Library's cursor to the loupe: instant thumbnail → embedded preview → (optionally) full decode.
struct LoupeRep: NSViewRepresentable {
    let cursorID: Int?
    let zoomed: Bool
    let revision: Int

    func makeNSView(context: Context) -> LoupeScrollView { LoupeScrollView(frame: .zero) }

    func updateNSView(_ view: LoupeScrollView, context: Context) {
        context.coordinator.sync(view, cursorID: cursorID, zoomed: zoomed)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private let lib = Library.shared
        private let pipeline = ImagePipeline.shared
        private var shownID: Int?
        private var shownZoomed = false
        private var shownSize: CGSize = .zero

        /// `fullLoading` is observed by SwiftUI, so it must not change in the middle of a view update.
        private func setLoading(_ value: Bool) {
            DispatchQueue.main.async { [lib] in if lib.fullLoading != value { lib.fullLoading = value } }
        }

        func sync(_ view: LoupeScrollView, cursorID: Int?, zoomed: Bool) {
            guard let id = cursorID, lib.photos.indices.contains(id) else { return }
            let photo = lib.photos[id]

            if id != shownID {
                shownID = id
                shownZoomed = zoomed
                shownSize = photo.pixelSize
                present(view, photo, zoomed: zoomed)
                prefetchNeighbors(of: id)
                if zoomed { loadFull(view, photo) }
                return
            }
            // Same photo: zoom toggled, or its real pixel size just arrived.
            if zoomed != shownZoomed {
                shownZoomed = zoomed
                let point = view.pointerInDocument()
                if let img = pipeline.cachedFull(photo) ?? pipeline.cachedPreview(photo) ?? pipeline.cachedThumbnail(photo) {
                    view.show(img, logicalSize: photo.pixelSize == .zero ? nil : photo.pixelSize, zoomed: false)
                    view.apply(zoomed: zoomed, point: point)
                }
                if zoomed { loadFull(view, photo) } else { setLoading(false) }
            } else if photo.pixelSize != shownSize {
                shownSize = photo.pixelSize
                if let img = pipeline.cachedFull(photo) ?? pipeline.cachedPreview(photo) ?? pipeline.cachedThumbnail(photo) {
                    view.show(img, logicalSize: photo.pixelSize, zoomed: zoomed)
                }
            }
        }

        private func present(_ view: LoupeScrollView, _ photo: Photo, zoomed: Bool) {
            let id = photo.id
            let size = photo.pixelSize == .zero ? nil : photo.pixelSize
            setLoading(false)

            if let img = pipeline.cachedFull(photo), zoomed {
                view.show(img, logicalSize: size, zoomed: true)
            } else if let img = pipeline.cachedPreview(photo) ?? pipeline.cachedThumbnail(photo) {
                view.show(img, logicalSize: size, zoomed: zoomed)
            }
            pipeline.loadPreview(photo, priority: Priority.current) { [weak self, weak view] img in
                guard let self, let view, let img, self.shownID == id else { return }
                if self.shownZoomed, self.pipeline.cachedFull(photo) != nil { return }
                view.show(img, logicalSize: self.lib.photos[id].pixelSize == .zero ? nil : self.lib.photos[id].pixelSize, zoomed: self.shownZoomed)
            }
        }

        private func loadFull(_ view: LoupeScrollView, _ photo: Photo) {
            let id = photo.id
            if pipeline.cachedFull(photo) != nil {
                if let img = pipeline.cachedFull(photo) {
                    view.show(img, logicalSize: CGSize(width: img.width, height: img.height), zoomed: true)
                }
                setLoading(false)
                return
            }
            setLoading(true)
            pipeline.loadFull(photo) { [weak self, weak view] img in
                guard let self, let view, self.shownID == id else { return }
                self.setLoading(false)
                guard let img, self.shownZoomed else { return }
                // The decoded image is the ground truth for pixel dimensions.
                let size = CGSize(width: img.width, height: img.height)
                self.lib.photos[id].pixelSize = size
                self.shownSize = size
                let point = view.pointerInDocument()
                view.show(img, logicalSize: size, zoomed: true)
                if let point { view.apply(zoomed: true, point: point) }
            }
        }

        private func prefetchNeighbors(of id: Int) {
            let neighbors = lib.neighborIDs(radius: 3)
            var keep = Set(neighbors.map { lib.photos[$0].url.path })
            keep.insert(lib.photos[id].url.path)
            pipeline.cancelPreviews(except: keep)
            for (i, n) in neighbors.enumerated() {
                pipeline.loadPreview(lib.photos[n], priority: Priority.neighbor - i) { _ in }
            }
        }
    }
}
