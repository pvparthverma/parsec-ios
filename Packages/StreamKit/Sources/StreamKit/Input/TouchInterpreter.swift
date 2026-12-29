import CoreGraphics
import Foundation

public enum TouchMode: String, Codable, CaseIterable, Sendable {
    /// The screen behaves like a laptop trackpad.
    case trackpad
    /// Taps land where the finger does.
    case direct
}

/// Works out what a finger gesture means.
///
/// It has no clock and no UIKit dependency: the view passes in times and
/// positions, and calls `holdElapsed` when `holdDeadline` passes.
public struct TouchInterpreter {
    public enum Action: Equatable, Sendable {
        /// Move the pointer by a distance in points.
        case moveBy(CGSize)
        /// Move the pointer to a position in the view.
        case moveTo(CGPoint)
        case press(MouseButton)
        case release(MouseButton)
        case scroll(CGSize)
        case zoom(factor: CGFloat, center: CGPoint)
        case pan(CGSize)
        case toggleKeyboard
        /// A held finger just became a drag or a right-click.
        case holdFeedback
    }

    static let slop: CGFloat = 9
    static let tapDuration: TimeInterval = 0.28
    static let holdDuration: TimeInterval = 0.42
    /// How soon after a tap a second touch counts as "tap, then drag".
    static let tapDragWindow: TimeInterval = 0.26
    static let pinchThreshold: CGFloat = 18

    public var mode: TouchMode
    /// When set, the view should call `holdElapsed` at this time.
    public private(set) var holdDeadline: TimeInterval?

    private enum Gesture { case undecided, moving, dragging, scrolling, zooming, finished }

    private var touches: [Int: CGPoint] = [:]
    private var gesture = Gesture.undecided
    private var maximumTouches = 0
    private var startTime: TimeInterval = 0
    private var startPoint: CGPoint = .zero
    private var lastCenter: CGPoint = .zero
    private var startCenter: CGPoint = .zero
    private var lastSpread: CGFloat = 0
    private var startSpread: CGFloat = 0
    private var lastTapTime: TimeInterval = -.infinity
    private var lastTapPoint: CGPoint = .zero
    private var isTapDragCandidate = false

    public init(mode: TouchMode) { self.mode = mode }

    public mutating func began(_ id: Int, at point: CGPoint, time: TimeInterval) -> [Action] {
        touches[id] = point
        maximumTouches = max(maximumTouches, touches.count)
        guard touches.count == 1 else {
            holdDeadline = nil
            // Another finger turns a drag into something else, so let go first.
            var actions: [Action] = []
            if gesture == .dragging { actions.append(.release(.left)) }
            gesture = gesture == .dragging ? .finished : .undecided
            startCenter = center
            lastCenter = center
            startSpread = spread
            lastSpread = spread
            return actions
        }
        gesture = .undecided
        maximumTouches = 1
        startTime = time
        startPoint = point
        lastCenter = point
        isTapDragCandidate = mode == .trackpad
            && time - lastTapTime < Self.tapDragWindow
            && distance(point, lastTapPoint) < 60
        holdDeadline = time + Self.holdDuration
        return []
    }

    public mutating func moved(_ id: Int, to point: CGPoint, time: TimeInterval) -> [Action] {
        guard let previous = touches[id] else { return [] }
        touches[id] = point
        if maximumTouches == 1 { return movedOneFinger(from: previous, to: point) }
        guard touches.count >= 2, gesture != .finished else { return [] }
        return movedTogether()
    }

    public mutating func ended(_ id: Int, at point: CGPoint, time: TimeInterval) -> [Action] {
        guard touches.removeValue(forKey: id) != nil else { return [] }
        guard touches.isEmpty else { return [] }
        holdDeadline = nil
        defer {
            gesture = .undecided
            maximumTouches = 0
        }
        switch gesture {
        case .dragging: return [.release(.left)]
        case .undecided where time - startTime < Self.tapDuration + (maximumTouches > 1 ? 0.12 : 0):
            return tapped(at: point, time: time)
        default: return []
        }
    }

    /// The system took the touches away, for example for a notification.
    public mutating func cancelled() -> [Action] {
        let wasDragging = gesture == .dragging
        touches.removeAll()
        gesture = .undecided
        maximumTouches = 0
        holdDeadline = nil
        return wasDragging ? [.release(.left)] : []
    }

    public mutating func holdElapsed() -> [Action] {
        guard holdDeadline != nil, gesture == .undecided, touches.count == 1, maximumTouches == 1 else { return [] }
        holdDeadline = nil
        switch mode {
        case .trackpad:
            gesture = .dragging
            return [.press(.left), .holdFeedback]
        case .direct:
            gesture = .finished
            return [.moveTo(startPoint), .press(.right), .release(.right), .holdFeedback]
        }
    }

    // MARK: -

    private mutating func movedOneFinger(from previous: CGPoint, to point: CGPoint) -> [Action] {
        var actions: [Action] = []
        if gesture == .undecided {
            guard distance(point, startPoint) > Self.slop else { return [] }
            holdDeadline = nil
            if mode == .direct {
                gesture = .dragging
                return [.moveTo(startPoint), .press(.left), .moveTo(point)]
            }
            if isTapDragCandidate {
                gesture = .dragging
                actions.append(.press(.left))
            } else {
                gesture = .moving
            }
            // Include the movement made while deciding, so the pointer doesn't lag behind.
            actions.append(.moveBy(CGSize(width: point.x - startPoint.x, height: point.y - startPoint.y)))
            return actions
        }
        guard gesture == .moving || gesture == .dragging else { return [] }
        if mode == .direct { return [.moveTo(point)] }
        return [.moveBy(CGSize(width: point.x - previous.x, height: point.y - previous.y))]
    }

    private mutating func movedTogether() -> [Action] {
        let center = center, spread = spread
        defer {
            lastCenter = center
            lastSpread = spread
        }
        if gesture == .undecided, touches.count == 2 {
            if abs(spread - startSpread) > Self.pinchThreshold {
                gesture = .zooming
            } else if distance(center, startCenter) > Self.slop {
                gesture = .scrolling
            }
        } else if gesture == .undecided, distance(center, startCenter) > Self.slop * 2 {
            gesture = .finished
        }
        let delta = CGSize(width: center.x - lastCenter.x, height: center.y - lastCenter.y)
        switch gesture {
        case .scrolling: return [.scroll(delta)]
        case .zooming where lastSpread > 1: return [.zoom(factor: spread / lastSpread, center: center), .pan(delta)]
        default: return []
        }
    }

    private mutating func tapped(at point: CGPoint, time: TimeInterval) -> [Action] {
        switch maximumTouches {
        case 1:
            lastTapTime = time
            lastTapPoint = point
            let click: [Action] = [.press(.left), .release(.left)]
            return mode == .direct ? [.moveTo(startPoint)] + click : click
        case 2:
            let click: [Action] = [.press(.right), .release(.right)]
            return mode == .direct ? [.moveTo(startCenter)] + click : click
        case 3:
            return [.toggleKeyboard]
        default:
            return []
        }
    }

    private var center: CGPoint {
        guard !touches.isEmpty else { return lastCenter }
        let total = touches.values.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: total.x / CGFloat(touches.count), y: total.y / CGFloat(touches.count))
    }

    private var spread: CGFloat {
        guard touches.count == 2 else { return 0 }
        let points = Array(touches.values)
        return distance(points[0], points[1])
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}
