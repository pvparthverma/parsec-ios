import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import StreamKit

/// A drawn desktop that shows what input it received: typed text, clicks, scrolling and dragging.
public final class FakeDesktop: @unchecked Sendable {
    public let size: CGSize

    private let lock = NSLock()
    private var typed = ""
    private var pointer = CGPoint(x: 0.5, y: 0.5)
    private var lastClick: (point: CGPoint, name: String)?
    private var isDragging = false
    private var windowOrigin = CGPoint(x: 0.08, y: 0.12)
    private var scroll: CGFloat = 0
    private var shift = false
    private var lastEvent = "Waiting for input"
    private var frame = 0

    init(size: CGSize) { self.size = size }

    /// Everything typed so far.
    public var text: String { lock.withLock { typed } }

    func handle(_ message: ControlMessage) {
        lock.withLock {
            switch message.kind {
            case .mouseMotion:
                let previous = pointer
                if message.a == 0 {
                    pointer = CGPoint(x: CGFloat(message.b) / size.width, y: CGFloat(message.c) / size.height)
                } else {
                    pointer.x += CGFloat(message.b) / size.width
                    pointer.y += CGFloat(message.c) / size.height
                }
                if isDragging {
                    windowOrigin.x += pointer.x - previous.x
                    windowOrigin.y += pointer.y - previous.y
                }
            case .mouseButton:
                let name = MouseButton(rawValue: message.a).map { "\($0)" } ?? "?"
                if message.a == 1 { isDragging = message.b == 1 }
                if message.b == 1 { lastClick = (pointer, name) }
                lastEvent = "\(name) button \(message.b == 1 ? "down" : "up")"
            case .mouseWheel:
                scroll += CGFloat(message.b)
                lastEvent = "wheel \(message.a), \(message.b)"
            case .keyboard:
                type(message.a, down: message.c == 1)
            default: break
            }
        }
    }

    private func type(_ code: Int32, down: Bool) {
        lastEvent = "key \(code) \(down ? "down" : "up")"
        if code == Key.shift.rawValue { shift = down }
        guard down else { return }
        if code == Key.backspace.rawValue {
            typed = String(typed.dropLast())
        } else if let character = Self.characters[Keystroke(code: code, shift: shift)] {
            typed.append(character)
        }
    }

    private static let characters: [Keystroke: Character] = {
        var table: [Keystroke: Character] = [:]
        for scalar in UInt8(32)...126 {
            let character = Character(UnicodeScalar(scalar))
            if let stroke = Keystroke(typing: character) { table[stroke] = character }
        }
        return table
    }()

    func render() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        lock.withLock {
            frame += 1
            draw(context)
        }
        return buffer
    }

    // Everything below is laid out for a 1280-wide desktop and scaled to fit.
    private func draw(_ context: CGContext) {
        let unit = size.width / 1280
        context.scaleBy(x: unit, y: unit)
        let height = size.height / unit

        let colors = [rgb(0x24, 0x3B, 0x55), rgb(0xD0, 0x6B, 0x4C)] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1280, y: height), options: [])
        }

        // A clock proves that frames are live.
        text(context, String(format: "frame %06d", frame), at: CGPoint(x: 1090, y: height - 14), size: 18, color: rgb(255, 255, 255))
        text(context, lastEvent, at: CGPoint(x: 24, y: height - 14), size: 18, color: rgb(255, 255, 255))

        let editor = CGRect(x: windowOrigin.x * 1280, y: windowOrigin.y * height, width: 560, height: 330)
        window(context, editor, title: "Notes")
        let shown = typed.isEmpty ? "Type something…" : typed
        for (line, row) in wrap(shown, width: 38).suffix(8).enumerated() {
            text(context, row, at: CGPoint(x: editor.minX + 20, y: editor.minY + 76 + CGFloat(line) * 30), size: 22,
                 color: typed.isEmpty ? rgb(150, 150, 150) : rgb(30, 30, 30))
        }

        let list = CGRect(x: 800, y: 110, width: 400, height: 460)
        window(context, list, title: "Files")
        context.saveGState()
        context.clip(to: CGRect(x: list.minX, y: list.minY + 40, width: list.width, height: list.height - 40))
        for item in 0..<60 {
            let y = list.minY + 76 + CGFloat(item) * 34 + scroll
            guard y > list.minY, y < list.maxY + 34 else { continue }
            text(context, "Document \(item + 1)", at: CGPoint(x: list.minX + 24, y: y), size: 20, color: rgb(40, 40, 40))
        }
        context.restoreGState()

        if let lastClick {
            let center = CGPoint(x: lastClick.point.x * 1280, y: lastClick.point.y * height)
            context.setStrokeColor(lastClick.name == "right" ? rgb(255, 210, 60) : rgb(120, 240, 200))
            context.setLineWidth(4)
            context.strokeEllipse(in: CGRect(x: center.x - 18, y: center.y - 18, width: 36, height: 36))
        }
    }

    private func window(_ context: CGContext, _ frame: CGRect, title: String) {
        context.setFillColor(rgb(250, 249, 246))
        context.fill(frame)
        context.setFillColor(rgb(0x1C, 0x2B, 0x36))
        context.fill(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 40))
        text(context, title, at: CGPoint(x: frame.minX + 16, y: frame.minY + 27), size: 20, color: rgb(255, 255, 255))
    }

    private func wrap(_ string: String, width: Int) -> [String] {
        stride(from: 0, to: max(string.count, 1), by: width).map { String(string.dropFirst($0).prefix(width)) }
    }

    private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1) }

    private func text(_ context: CGContext, _ string: String, at point: CGPoint, size: CGFloat, color: CGColor) {
        let attributes = [
            kCTFontAttributeName: CTFontCreateWithName("Menlo" as CFString, size, nil), kCTForegroundColorAttributeName: color,
        ] as CFDictionary
        guard let attributed = CFAttributedStringCreate(nil, string as CFString, attributes) else { return }
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        context.scaleBy(x: 1, y: -1)
        context.textPosition = .zero
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        context.restoreGState()
    }
}
