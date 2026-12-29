import CoreGraphics
import Foundation

/// Trackpad-style acceleration: slow movement is precise, quick movement covers ground.
public struct PointerAcceleration: Sendable {
    public var sensitivity: CGFloat
    private var lastTime: TimeInterval?
    private var speed: CGFloat = 0

    public init(sensitivity: CGFloat = 1) { self.sensitivity = sensitivity }

    public mutating func reset() {
        lastTime = nil
        speed = 0
    }

    public mutating func apply(_ delta: CGSize, time: TimeInterval) -> CGSize {
        let elapsed = lastTime.map { max(time - $0, 1.0 / 240) } ?? 1.0 / 60
        lastTime = time
        // Points per second, smoothed so a single noisy sample doesn't make the pointer jump.
        let current = hypot(delta.width, delta.height) / elapsed
        speed += (min(current, 4000) - speed) * 0.35
        let gain = sensitivity * (1 + min(max(speed - 120, 0) / 700, 1.6))
        return CGSize(width: delta.width * gain, height: delta.height * gain)
    }
}

/// Carries fractions over between messages, since the wire format only has whole numbers.
public struct IntegerAccumulator: Sendable {
    private var remainder = CGSize.zero

    public init() {}

    public mutating func add(_ delta: CGSize) -> (x: Int32, y: Int32)? {
        remainder.width += delta.width
        remainder.height += delta.height
        let x = remainder.width.rounded(.towardZero), y = remainder.height.rounded(.towardZero)
        remainder.width -= x
        remainder.height -= y
        guard x != 0 || y != 0 else { return nil }
        return (Int32(clamping: Int(x)), Int32(clamping: Int(y)))
    }
}
