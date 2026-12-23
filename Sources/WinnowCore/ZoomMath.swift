import CoreGraphics

/// Where a zoomed photo sits. Offsets are from the middle of the view, in points, applied after scaling.
enum ZoomMath {
    /// The size a photo has on screen before zooming: as large as fits.
    static func fitted(_ picture: CGSize, in view: CGSize) -> CGSize {
        guard picture.width > 0, picture.height > 0 else { return .zero }
        let s = min(view.width / picture.width, view.height / picture.height)
        return CGSize(width: picture.width * s, height: picture.height * s)
    }

    /// Keeps the photo's edges from coming inside the view's: no dragging it off the screen. A side that is shorter
    /// than the view stays centered. `covered` is the height of the bar over the bottom of the view: the photo can be
    /// pulled up far enough to see what is behind it.
    static func clamped(_ offset: CGSize, scale: CGFloat, fitted: CGSize, view: CGSize, covered: CGFloat = 0) -> CGSize {
        let x = max(0, (fitted.width * scale - view.width) / 2), y = (fitted.height * scale - view.height) / 2
        return CGSize(width: min(max(offset.width, -x), x), height: min(max(offset.height, min(0, -y - covered)), max(0, y)))
    }

    /// The offset that keeps the spot under `point` (in the view, from its top left) under it as the scale changes.
    static func offset(zoomingAt point: CGPoint, from old: CGFloat, _ offset: CGSize, to new: CGFloat, view: CGSize) -> CGSize {
        guard old > 0 else { return offset }
        let px = point.x - view.width / 2, py = point.y - view.height / 2
        return CGSize(width: px - (px - offset.width) * new / old, height: py - (py - offset.height) * new / old)
    }
}

enum SwipeMath {
    /// Which photo a finished swipe goes to: 1 for the next, -1 for the one before, 0 to stay. `flick` is where the
    /// finger's speed would carry it, so a short quick swipe counts and one pulled back at the end does not.
    static func step(moved: CGFloat, flick: CGFloat, width: CGFloat) -> Int {
        let enough = min(width * 0.25, 160)
        guard abs(flick) > enough, (flick < 0) == (moved < 0) else { return 0 }
        return flick < 0 ? 1 : -1
    }
}
