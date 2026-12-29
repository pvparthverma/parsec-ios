import CoreGraphics

/// Places the PC's picture on screen and converts between the two coordinate spaces.
public struct Viewport: Equatable, Sendable {
    public static let zoomRange: ClosedRange<CGFloat> = 1...6

    /// Size of the view, in points.
    public var container: CGSize = .zero
    /// Size of the picture, in stream pixels.
    public var video: CGSize = .zero
    /// Height covered by the on-screen keyboard.
    public var bottomInset: CGFloat = 0
    public private(set) var zoom: CGFloat = 1
    private var offset: CGPoint = .zero

    public init() {}

    public var isReady: Bool { container.width > 0 && container.height > 0 && video.width > 0 && video.height > 0 }

    /// Points per stream pixel.
    public var scale: CGFloat {
        guard isReady else { return 1 }
        return min(container.width / video.width, container.height / video.height) * zoom
    }

    /// Where the picture is drawn, in view coordinates.
    public var videoFrame: CGRect {
        guard isReady else { return .zero }
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(
            x: (container.width - size.width) / 2 + offset.x,
            y: (container.height - size.height) / 2 + offset.y,
            width: size.width, height: size.height)
    }

    public func streamPoint(at point: CGPoint) -> CGPoint {
        let frame = videoFrame
        return clamp(CGPoint(x: (point.x - frame.minX) / scale, y: (point.y - frame.minY) / scale))
    }

    public func viewPoint(for point: CGPoint) -> CGPoint {
        let frame = videoFrame
        return CGPoint(x: frame.minX + point.x * scale, y: frame.minY + point.y * scale)
    }

    /// Limits a position to the last addressable pixel.
    public func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 0), max(video.width - 1, 0)),
            y: min(max(point.y, 0), max(video.height - 1, 0)))
    }

    /// Changes the zoom while keeping whatever is under `anchor` in place.
    public mutating func setZoom(_ newZoom: CGFloat, around anchor: CGPoint) {
        guard isReady else { return }
        let frame = videoFrame
        let pinned = CGPoint(x: (anchor.x - frame.minX) / scale, y: (anchor.y - frame.minY) / scale)
        zoom = min(max(newZoom, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        let moved = viewPoint(for: pinned)
        pan(by: CGSize(width: anchor.x - moved.x, height: anchor.y - moved.y))
    }

    public mutating func pan(by delta: CGSize) {
        offset.x += delta.width
        offset.y += delta.height
        constrain()
    }

    public mutating func resetZoom() {
        zoom = 1
        offset = .zero
        constrain()
    }

    /// Scrolls just far enough to keep a stream position comfortably in view.
    public mutating func reveal(_ point: CGPoint, margin: CGFloat = 56) {
        guard isReady else { return }
        let position = viewPoint(for: point)
        let visible = CGSize(width: container.width, height: container.height - bottomInset)
        let horizontal = min(margin, visible.width / 3), vertical = min(margin, visible.height / 3)
        var delta = CGSize.zero
        if position.x < horizontal { delta.width = horizontal - position.x }
        if position.x > visible.width - horizontal { delta.width = visible.width - horizontal - position.x }
        if position.y < vertical { delta.height = vertical - position.y }
        if position.y > visible.height - vertical { delta.height = visible.height - vertical - position.y }
        pan(by: delta)
    }

    /// Re-applies the limits after the container, video or keyboard changes.
    public mutating func constrain() {
        guard isReady else { return }
        let width = video.width * scale, height = video.height * scale
        let slackX = max(0, (width - container.width) / 2)
        offset.x = min(max(offset.x, -slackX), slackX)

        // Vertically, work with the part the keyboard leaves free: centre the picture there if it fits,
        // otherwise let either edge be scrolled into view.
        let visible = container.height - bottomInset
        let centered = (container.height - height) / 2
        if height <= visible {
            offset.y = (visible - height) / 2 - centered
        } else {
            offset.y = min(max(offset.y, visible - height - centered), -centered)
        }
    }
}
