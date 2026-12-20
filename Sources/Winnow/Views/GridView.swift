import AppKit
import SwiftUI

enum Theme {
    static let window = NSColor(white: 0.105, alpha: 1)
    static let card = NSColor(white: 0.155, alpha: 1)
    static let cardSelected = NSColor(white: 0.235, alpha: 1)
    static let placeholder = NSColor(white: 0.20, alpha: 1)
    static let caption = NSColor(white: 0.72, alpha: 1)
    static let captionSelected = NSColor(white: 0.95, alpha: 1)
    static let ring = NSColor(white: 1.0, alpha: 0.92)
}

/// The contact sheet. Drawn by hand (only the visible rows, every frame) rather than built
/// from views — that is what keeps scrolling a 5,000-photo card at 60 fps.
final class GridView: NSView, NSDraggingSource, GridEventSink {
    private let lib = Library.shared
    private let pipeline = ImagePipeline.shared

    var cellSize: CGFloat = 200 {
        didSet { if oldValue != cellSize { recomputeLayout(); keepCursorVisible(center: true) } }
    }

    private let pad: CGFloat = 18
    private let gap: CGFloat = 14
    private let captionH: CGFloat = 30
    private var cellH: CGFloat { cellSize + captionH }
    private var cols = 1
    private var x0: CGFloat = 0
    private var laying = false

    // interaction state
    private var downPoint: NSPoint = .zero
    private var downID: Int?
    private var collapseOnUp = false
    private var dragStarted = false
    private var rubber: NSRect?
    private var rubberBase: Set<Int> = []
    private var requested: Set<Int> = []
    private var prefetchWork: DispatchWorkItem?

    private static let nameAttrs: [NSAttributedString.Key: Any] = {
        let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingMiddle
        return [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .paragraphStyle: p]
    }()
    private static let starAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .bold)]

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func keyDown(with event: NSEvent) {}          // keys are routed by KeyRouter

    // MARK: - Layout

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        recomputeLayout()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let clip = superview as? NSClipView else { return }
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        NotificationCenter.default.addObserver(self, selector: #selector(clipResized), name: NSView.frameDidChangeNotification, object: clip)
        syncWidthToClip()
    }

    @objc private func scrolled() { schedulePrefetch(); updateScrolledDown() }

    /// More than a screen down? A new sort order keeps the current photo in view, which can leave the grid far down
    /// the list, so the back-to-top button appears past one viewport height.
    private func updateScrolledDown() {
        guard let clip = superview as? NSClipView else { return }
        let far = clip.bounds.origin.y > clip.bounds.height
        if far != lib.gridScrolledDown { lib.gridScrolledDown = far }
    }

    func scrollToTop() {
        guard let clip = superview as? NSClipView, let scroll = enclosingScrollView else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            clip.animator().setBoundsOrigin(.zero)
        } completionHandler: { scroll.reflectScrolledClipView(clip) }
    }
    @objc private func clipResized() { syncWidthToClip() }

    /// Always exactly as wide as the visible area (autoresizing masks drift if the clip was
    /// a different size when the document view was attached).
    private func syncWidthToClip() {
        guard let clip = superview as? NSClipView, clip.bounds.width > 0 else { return }
        if abs(frame.width - clip.bounds.width) > 0.5 {
            setFrameSize(NSSize(width: clip.bounds.width, height: frame.height))
        } else {
            recomputeLayout()
        }
    }

    private func recomputeLayout() {
        guard !laying else { return }
        laying = true; defer { laying = false }

        let w = bounds.width
        let usable = max(1, w - 2 * pad)
        cols = max(1, Int((usable + gap) / (cellSize + gap)))
        let used = CGFloat(cols) * cellSize + CGFloat(cols - 1) * gap
        x0 = max(pad, (w - used) / 2)
        lib.columns = cols

        let rows = (lib.visible.count + cols - 1) / cols
        let content = pad * 2 + CGFloat(rows) * (cellH + gap) - (rows > 0 ? gap : 0)
        let height = max(content, enclosingScrollView?.contentSize.height ?? 0)
        if abs(frame.height - height) > 0.5 { super.setFrameSize(NSSize(width: w, height: height)) }
        needsDisplay = true
    }

    private func rect(forPos pos: Int) -> NSRect {
        let row = pos / cols, col = pos % cols
        return NSRect(x: x0 + CGFloat(col) * (cellSize + gap),
                      y: pad + CGFloat(row) * (cellH + gap),
                      width: cellSize, height: cellH)
    }

    private func pos(at p: NSPoint) -> Int? {
        let fx = (p.x - x0) / (cellSize + gap), fy = (p.y - pad) / (cellH + gap)
        guard fx >= 0, fy >= 0 else { return nil }
        let col = Int(fx), row = Int(fy)
        guard col < cols else { return nil }
        guard (fx - CGFloat(col)) * (cellSize + gap) <= cellSize,
              (fy - CGFloat(row)) * (cellH + gap) <= cellH else { return nil }
        let pos = row * cols + col
        return pos < lib.visible.count ? pos : nil
    }

    private func positions(in rect: NSRect, pad extra: CGFloat = 0) -> Range<Int> {
        let rowH = cellH + gap
        let r0 = max(0, Int(floor((rect.minY - pad) / rowH)) - Int(extra))
        let r1 = max(r0, Int(floor((rect.maxY - pad) / rowH)) + Int(extra))
        let n = lib.visible.count
        return min(n, r0 * cols)..<min(n, (r1 + 1) * cols)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        Theme.window.setFill(); dirtyRect.fill()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        for pos in positions(in: dirtyRect) {
            let r = rect(forPos: pos)
            if r.intersects(dirtyRect) { drawCell(pos, r, ctx) }
        }
        if let rubber {
            NSColor.white.withAlphaComponent(0.10).setFill(); rubber.fill()
            NSColor.white.withAlphaComponent(0.55).setStroke()
            let path = NSBezierPath(rect: rubber.insetBy(dx: 0.5, dy: 0.5)); path.lineWidth = 1; path.stroke()
        }
    }

    private func drawCell(_ pos: Int, _ r: NSRect, _ ctx: CGContext) {
        let id = lib.visible[pos]
        let photo = lib.photos[id]
        let selected = lib.selection.contains(id)

        let card = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        (selected ? Theme.cardSelected : Theme.card).setFill()
        card.fill()

        // thumbnail
        let area = NSRect(x: r.minX + 6, y: r.minY + 6, width: r.width - 12, height: cellSize - 12)
        if let img = pipeline.cachedThumbnail(photo) {
            let fitted = Self.aspectFit(CGSize(width: img.width, height: img.height), in: area)
            ctx.saveGState()
            ctx.setAlpha(photo.rejected ? 0.28 : 1)
            ctx.interpolationQuality = .medium
            ctx.translateBy(x: fitted.minX, y: fitted.maxY)
            ctx.scaleBy(x: 1, y: -1)                               // the view is flipped
            ctx.draw(img, in: CGRect(origin: .zero, size: fitted.size))
            ctx.restoreGState()
        } else {
            Theme.placeholder.setFill()
            NSBezierPath(roundedRect: area.insetBy(dx: 0, dy: area.height * 0.17), xRadius: 4, yRadius: 4).fill()
            requestThumbnail(id, photo, priority: Priority.visible)
        }

        // caption (filled with the label color when the photo is labeled)
        let cap = NSRect(x: r.minX, y: r.minY + cellSize, width: r.width, height: captionH)
        if let label = photo.label {
            ctx.saveGState()
            card.addClip()
            label.nsColor.setFill(); cap.fill()
            ctx.restoreGState()
        }
        let textColor = photo.label?.textColor ?? (selected ? Theme.captionSelected : Theme.caption)
        var nameAttrs = Self.nameAttrs
        nameAttrs[.foregroundColor] = textColor

        let stars = photo.rating > 0 ? String(repeating: "★", count: photo.rating) : ""
        var starWidth: CGFloat = 0
        if !stars.isEmpty {
            var a = Self.starAttrs
            a[.foregroundColor] = photo.label == nil ? NSColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1) : textColor
            let size = (stars as NSString).size(withAttributes: a)
            starWidth = size.width + 6
            (stars as NSString).draw(at: NSPoint(x: cap.maxX - size.width - 9, y: cap.minY + (captionH - size.height) / 2), withAttributes: a)
        }
        let nameRect = NSRect(x: cap.minX + 10, y: cap.minY + 8, width: cap.width - 20 - starWidth, height: 16)
        (photo.name as NSString).draw(in: nameRect, withAttributes: nameAttrs)

        // rejected badge
        if photo.rejected {
            let badge = NSRect(x: area.maxX - 24, y: area.minY + 4, width: 20, height: 20)
            NSColor(srgbRed: 1, green: 0.27, blue: 0.23, alpha: 1).setFill()
            NSBezierPath(ovalIn: badge).fill()
            let x = NSBezierPath()
            x.move(to: NSPoint(x: badge.minX + 6.5, y: badge.minY + 6.5)); x.line(to: NSPoint(x: badge.maxX - 6.5, y: badge.maxY - 6.5))
            x.move(to: NSPoint(x: badge.maxX - 6.5, y: badge.minY + 6.5)); x.line(to: NSPoint(x: badge.minX + 6.5, y: badge.maxY - 6.5))
            NSColor.white.setStroke(); x.lineWidth = 2; x.lineCapStyle = .round; x.stroke()
        }

        if selected {
            Theme.ring.setStroke()
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 7.5, yRadius: 7.5)
            ring.lineWidth = 2.5; ring.stroke()
        }
    }

    private static func aspectFit(_ size: CGSize, in rect: NSRect) -> NSRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    // MARK: - Thumbnail requests

    private func requestThumbnail(_ id: Int, _ photo: Photo, priority: Int) {
        if requested.contains(id) {
            return
        }
        requested.insert(id)
        pipeline.loadThumbnail(photo, priority: priority) { [weak self] _ in
            guard let self else { return }
            self.requested.remove(id)
            self.invalidate(id)
        }
    }

    private func schedulePrefetch() {
        prefetchWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.prefetchNearby() }
        prefetchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
    }

    /// Raise the priority of what's on screen and a few screens either side.
    private func prefetchNearby() {
        guard !lib.visible.isEmpty else { return }
        let vr = visibleRect
        let onScreen = positions(in: vr)
        for p in positions(in: vr, pad: 6) {
            let id = lib.visible[p]
            let photo = lib.photos[id]
            if pipeline.cachedThumbnail(photo) == nil {
                let pr = onScreen.contains(p) ? Priority.visible : Priority.near
                if requested.contains(id) {
                    pipeline.loadThumbnail(photo, priority: pr) { _ in }   // joins the job, raising its priority
                } else {
                    requestThumbnail(id, photo, priority: pr)
                }
            }
        }
    }

    private func invalidate(_ id: Int) {
        guard let p = lib.position(of: id) else { return }
        let r = rect(forPos: p)
        if r.intersects(visibleRect) { setNeedsDisplay(r.insetBy(dx: -4, dy: -4)) }
    }

    // MARK: - GridEventSink

    func libraryReloaded() {
        requested.removeAll()
        recomputeLayout()
        needsDisplay = true
        schedulePrefetch()
        updateScrolledDown()
    }

    func libraryItemsChanged(_ ids: [Int]) { ids.forEach(invalidate) }

    func librarySelectionChanged(_ ids: Set<Int>, scrollToCursor: Bool) {
        // Big changes (Select All, Select None, a long ⇧-click range) repaint everything; AppKit only
        // draws what is exposed, so this costs one screenful no matter how large the folder is.
        if ids.count > 60 { needsDisplay = true } else { ids.forEach(invalidate) }
        if scrollToCursor { keepCursorVisible(center: false) }
    }

    private func keepCursorVisible(center: Bool) {
        guard let c = lib.cursorID, let p = lib.position(of: c) else { return }
        let r = rect(forPos: p)
        if center {
            let target = NSRect(x: 0, y: r.midY - visibleRect.height / 2, width: 1, height: visibleRect.height)
            scrollToVisible(target)
        } else {
            scrollToVisible(r.insetBy(dx: 0, dy: -gap))
        }
        schedulePrefetch()
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let mods = event.modifierFlags
        let extending = mods.contains(.shift) || mods.contains(.command)
        downPoint = p; dragStarted = false; collapseOnUp = false; rubber = nil

        if let pos = pos(at: p) {
            let id = lib.visible[pos]
            downID = id
            if event.clickCount >= 2 { lib.showLoupe(); return }
            if extending {
                lib.click(id: id, shift: mods.contains(.shift), command: mods.contains(.command))
            } else if lib.selection.contains(id) && lib.selection.count > 1 {
                collapseOnUp = true                                // might be the start of a drag
                lib.setCursorKeepingSelection(id)
            } else {
                lib.click(id: id, shift: false, command: false)
            }
        } else {
            downID = nil
            rubberBase = extending ? lib.selection : []
            if !extending { lib.deselectAll() }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let id = downID {
            guard !dragStarted, hypot(p.x - downPoint.x, p.y - downPoint.y) > 5 else { return }
            dragStarted = true
            collapseOnUp = false
            if !lib.selection.contains(id) { lib.click(id: id, shift: false, command: false) }
            beginDrag(with: event)
        } else {
            autoscroll(with: event)
            let q = convert(event.locationInWindow, from: nil)
            let r = NSRect(x: min(downPoint.x, q.x), y: min(downPoint.y, q.y), width: abs(q.x - downPoint.x), height: abs(q.y - downPoint.y))
            setNeedsDisplay((rubber ?? r).union(r).insetBy(dx: -2, dy: -2))
            rubber = r
            var ids = rubberBase
            for pos in positions(in: r) where rect(forPos: pos).intersects(r) { ids.insert(lib.visible[pos]) }
            if ids != lib.selection { lib.setSelectionFromRubberBand(ids) }
        }
    }

    override func mouseUp(with event: NSEvent) {
        if collapseOnUp, let id = downID, !dragStarted { lib.click(id: id, shift: false, command: false) }
        if let r = rubber { setNeedsDisplay(r.insetBy(dx: -2, dy: -2)) }
        rubber = nil; collapseOnUp = false; dragStarted = false
    }

    // MARK: - Drag out (always a copy — never moves originals)

    private func beginDrag(with event: NSEvent) {
        let ids = lib.targetIDs
        guard !ids.isEmpty else { return }
        let start = convert(event.locationInWindow, from: nil)
        var items: [NSDraggingItem] = []
        let tiny = NSImage(size: NSSize(width: 1, height: 1))

        for (index, id) in ids.enumerated() {
            let photo = lib.photos[id]
            let files = lib.filesToTransfer(for: photo)
            for (fileIndex, url) in files.enumerated() {
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                if index < 4, fileIndex == 0, let thumb = pipeline.cachedThumbnail(photo) {
                    let h: CGFloat = 84
                    let w = h * CGFloat(thumb.width) / CGFloat(thumb.height)
                    let image = NSImage(cgImage: thumb, size: NSSize(width: w, height: h))
                    let offset = CGFloat(index) * 7
                    item.setDraggingFrame(NSRect(x: start.x - w / 2 + offset, y: start.y - h / 2 + offset, width: w, height: h), contents: image)
                } else {
                    item.setDraggingFrame(NSRect(x: start.x, y: start.y, width: 1, height: 1), contents: tiny)
                }
                items.append(item)
            }
        }
        lib.dragIDs = ids
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if !operation.isEmpty { TipGuide.shared.handle(.copied) }   // dropped somewhere that took the files
        DispatchQueue.main.async { [lib] in lib.dragIDs = [] }       // after the drop handlers have run
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    // MARK: - Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard let pos = pos(at: p) else { return nil }
        let id = lib.visible[pos]
        if !lib.selection.contains(id) { lib.click(id: id, shift: false, command: false) }

        let menu = NSMenu()
        let labelMenu = NSMenu()
        for label in ColorLabel.allCases {
            let item = NSMenuItem(title: "\(label.name)   (\(label.rawValue))", action: #selector(menuLabel(_:)), keyEquivalent: "")
            item.tag = label.rawValue; item.target = self
            item.image = Self.dot(label.nsColor)
            labelMenu.addItem(item)
        }
        labelMenu.addItem(.separator())
        let clear = NSMenuItem(title: "Clear Label   (0)", action: #selector(menuLabel(_:)), keyEquivalent: "")
        clear.tag = 0; clear.target = self
        labelMenu.addItem(clear)
        let labelItem = NSMenuItem(title: "Label", action: nil, keyEquivalent: ""); labelItem.submenu = labelMenu
        menu.addItem(labelItem)

        let reject = NSMenuItem(title: "Reject / Un-reject   (X)", action: #selector(menuReject), keyEquivalent: ""); reject.target = self
        menu.addItem(reject)
        menu.addItem(.separator())
        let copy = NSMenuItem(title: "Copy to Folder…", action: #selector(menuExport), keyEquivalent: ""); copy.target = self
        menu.addItem(copy)
        let reveal = NSMenuItem(title: "Reveal in Finder", action: #selector(menuReveal), keyEquivalent: ""); reveal.target = self
        menu.addItem(reveal)
        let open = NSMenuItem(title: "Open in Default App", action: #selector(menuOpen), keyEquivalent: ""); open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let delete = NSMenuItem(title: "Delete from Disk…", action: #selector(menuDelete), keyEquivalent: ""); delete.target = self
        menu.addItem(delete)
        return menu
    }

    @objc private func menuLabel(_ sender: NSMenuItem) { lib.setLabel(ColorLabel(rawValue: sender.tag), toggle: false) }
    @objc private func menuReject() { lib.toggleReject() }
    @objc private func menuExport() { lib.showExport = true }
    @objc private func menuReveal() { lib.revealInFinder() }
    @objc private func menuOpen() { lib.openInDefaultApp() }
    @objc private func menuDelete() { DeleteFlow.confirmAndDelete(lib.photosForDeletion, lib: lib) }

    private static func dot(_ color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill(); NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill(); return true
        }
        return image
    }
}

struct GridRep: NSViewRepresentable {
    var thumbSize: Double

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.window

        let grid = GridView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        grid.cellSize = CGFloat(thumbSize)
        scroll.documentView = grid
        Library.shared.grid = grid
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let grid = scroll.documentView as? GridView, grid.cellSize != CGFloat(thumbSize) {
            grid.cellSize = CGFloat(thumbSize)
        }
    }
}
