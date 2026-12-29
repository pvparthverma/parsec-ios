import CoreGraphics
import Testing
@testable import StreamKit

struct TouchInterpreterTests {
    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    private let click: [TouchInterpreter.Action] = [.press(.left), .release(.left)]

    @Test func tapClicks() {
        var touch = TouchInterpreter(mode: .trackpad)
        #expect(touch.began(1, at: point(50, 50), time: 0) == [])
        #expect(touch.moved(1, to: point(53, 51), time: 0.05) == [])
        #expect(touch.ended(1, at: point(53, 51), time: 0.1) == click)
    }

    @Test func dragMovesWithoutLosingTheFirstPoints() {
        var touch = TouchInterpreter(mode: .trackpad)
        _ = touch.began(1, at: point(0, 0), time: 0)
        #expect(touch.moved(1, to: point(6, 0), time: 0.02) == [])
        #expect(touch.moved(1, to: point(12, 0), time: 0.04) == [.moveBy(CGSize(width: 12, height: 0))])
        #expect(touch.moved(1, to: point(15, 2), time: 0.06) == [.moveBy(CGSize(width: 3, height: 2))])
        #expect(touch.ended(1, at: point(15, 2), time: 0.1) == [])
    }

    @Test func doubleTapClicksTwice() {
        var touch = TouchInterpreter(mode: .trackpad)
        _ = touch.began(1, at: point(50, 50), time: 0)
        #expect(touch.ended(1, at: point(50, 50), time: 0.08) == click)
        _ = touch.began(1, at: point(52, 50), time: 0.2)
        #expect(touch.ended(1, at: point(52, 50), time: 0.28) == click)
    }

    @Test func tapThenDragHoldsTheButton() {
        var touch = TouchInterpreter(mode: .trackpad)
        _ = touch.began(1, at: point(50, 50), time: 0)
        _ = touch.ended(1, at: point(50, 50), time: 0.08)
        _ = touch.began(1, at: point(50, 50), time: 0.2)
        #expect(touch.moved(1, to: point(70, 50), time: 0.25) == [.press(.left), .moveBy(CGSize(width: 20, height: 0))])
        #expect(touch.ended(1, at: point(70, 50), time: 0.4) == [.release(.left)])
    }

    @Test func holdingStartsADrag() {
        var touch = TouchInterpreter(mode: .trackpad)
        _ = touch.began(1, at: point(50, 50), time: 0)
        #expect(touch.holdDeadline == TouchInterpreter.holdDuration)
        #expect(touch.holdElapsed() == [.press(.left), .holdFeedback])
        #expect(touch.holdElapsed() == [])
        #expect(touch.moved(1, to: point(52, 50), time: 0.6) == [.moveBy(CGSize(width: 2, height: 0))])
        #expect(touch.cancelled() == [.release(.left)])
    }

    @Test func twoFingersRightClickScrollOrZoom() {
        var touch = TouchInterpreter(mode: .trackpad)
        func down() { _ = touch.began(1, at: point(100, 100), time: 0); _ = touch.began(2, at: point(200, 100), time: 0.02) }

        down()
        #expect(touch.ended(1, at: point(100, 100), time: 0.15) == [])
        #expect(touch.ended(2, at: point(200, 100), time: 0.17) == [.press(.right), .release(.right)])

        down()
        _ = touch.moved(1, to: point(100, 120), time: 0.05)
        let scroll = touch.moved(2, to: point(200, 120), time: 0.05)
        #expect(scroll == [.scroll(CGSize(width: 0, height: 10))])
        #expect(touch.ended(1, at: .zero, time: 0.1) + touch.ended(2, at: .zero, time: 0.1) == [])

        down()
        let zoom = touch.moved(2, to: point(250, 100), time: 0.05)
        #expect(zoom.first == .zoom(factor: 1.5, center: point(175, 100)))
        #expect(touch.ended(1, at: .zero, time: 0.1) + touch.ended(2, at: .zero, time: 0.1) == [])
    }

    @Test func threeFingerTapTogglesTheKeyboard() {
        var touch = TouchInterpreter(mode: .direct)
        for id in 1...3 { _ = touch.began(id, at: point(CGFloat(id) * 60, 100), time: 0) }
        #expect((1...3).flatMap { touch.ended($0, at: .zero, time: 0.15) } == [.toggleKeyboard])
    }

    @Test func secondFingerReleasesADrag() {
        var touch = TouchInterpreter(mode: .trackpad)
        _ = touch.began(1, at: point(50, 50), time: 0)
        _ = touch.holdElapsed()
        #expect(touch.began(2, at: point(90, 50), time: 0.6) == [.release(.left)])
        #expect(touch.ended(1, at: .zero, time: 0.7) + touch.ended(2, at: .zero, time: 0.7) == [])
    }

    @Test func directModeActsUnderTheFinger() {
        var touch = TouchInterpreter(mode: .direct)
        _ = touch.began(1, at: point(30, 40), time: 0)
        #expect(touch.ended(1, at: point(31, 40), time: 0.1) == [.moveTo(point(30, 40))] + click)
        _ = touch.began(1, at: point(30, 40), time: 1)
        #expect(touch.moved(1, to: point(60, 40), time: 1.1) == [.moveTo(point(30, 40)), .press(.left), .moveTo(point(60, 40))])
        #expect(touch.ended(1, at: point(60, 40), time: 1.2) == [.release(.left)])
        _ = touch.began(1, at: point(5, 6), time: 2)
        #expect(touch.holdElapsed() == [.moveTo(point(5, 6)), .press(.right), .release(.right), .holdFeedback])
        #expect(touch.ended(1, at: point(5, 6), time: 3) == [])
    }
}

struct ViewportTests {
    private var viewport: Viewport {
        var viewport = Viewport()
        viewport.container = CGSize(width: 800, height: 400)
        viewport.video = CGSize(width: 1920, height: 1080)
        return viewport
    }

    @Test func fitsAndConverts() {
        let frame = viewport.videoFrame
        #expect(abs(frame.height - 400) < 0.01 && abs(frame.midX - 400) < 0.01)
        let center = viewport.streamPoint(at: CGPoint(x: 400, y: 200))
        #expect(abs(center.x - 960) < 0.01 && abs(center.y - 540) < 0.01)
        #expect(viewport.streamPoint(at: CGPoint(x: -50, y: 999)) == CGPoint(x: 0, y: 1079))
    }

    @Test func zoomKeepsTheAnchorStill() {
        var viewport = viewport
        let anchor = CGPoint(x: 300, y: 150)
        let before = viewport.streamPoint(at: anchor)
        viewport.setZoom(2.5, around: anchor)
        let after = viewport.streamPoint(at: anchor)
        #expect(abs(before.x - after.x) < 0.5 && abs(before.y - after.y) < 0.5)
        viewport.setZoom(99, around: anchor)
        #expect(viewport.zoom == Viewport.zoomRange.upperBound)
        viewport.resetZoom()
        #expect(viewport.videoFrame == self.viewport.videoFrame)
    }

    @Test func staysClearOfTheKeyboard() {
        var viewport = viewport
        viewport.bottomInset = 220
        viewport.reveal(CGPoint(x: 960, y: 1079))
        #expect(viewport.viewPoint(for: CGPoint(x: 960, y: 1079)).y <= 180)
        viewport.bottomInset = 0
        viewport.constrain()
        #expect(viewport.videoFrame == self.viewport.videoFrame)
    }

    @Test func centersAboveTheKeyboardWhenItFits() {
        var viewport = Viewport()
        viewport.container = CGSize(width: 400, height: 870)
        viewport.video = CGSize(width: 1920, height: 1080)
        viewport.bottomInset = 370
        viewport.reveal(.zero)
        #expect(abs(viewport.videoFrame.midY - 250) < 0.01)
        viewport.bottomInset = 0
        viewport.constrain()
        #expect(abs(viewport.videoFrame.midY - 435) < 0.01)
    }
}

struct KeyTests {
    @Test func typesOnAUSLayout() {
        #expect(Keystroke(typing: "a") == Keystroke(code: 4))
        #expect(Keystroke(typing: "Z") == Keystroke(code: 29, shift: true))
        #expect(Keystroke(typing: "1") == Keystroke(code: 30))
        #expect(Keystroke(typing: "0") == Keystroke(code: 39))
        #expect(Keystroke(typing: "@") == Keystroke(code: 31, shift: true))
        #expect(Keystroke(typing: "\n") == Keystroke(code: 40))
        #expect(Keystroke(typing: "?") == Keystroke(code: 56, shift: true))
        #expect(Keystroke(typing: "”") == Keystroke(code: 52, shift: true))
        #expect(Keystroke(typing: "🙂") == nil && Keystroke(typing: "é") == nil)
        for scalar in 32...126 { #expect(Keystroke(typing: Character(UnicodeScalar(UInt8(scalar)))) != nil) }
    }

    @Test func keyCodesMatchTheUSBTable() {
        #expect([Key.slash, .capsLock, .f1, .f12, .delete, .up, .control, .windows].map(\.rawValue) == [56, 57, 58, 69, 76, 82, 224, 227])
    }

    @Test func releasesWhateverIsHeld() {
        var held = HeldInput()
        #expect(held.key(224, down: true) == .key(224, down: true))
        #expect(held.button(.left, down: true) == .button(.left, down: true))
        #expect(held.button(.left, down: true) == nil)
        #expect(held.key(4, down: false) == nil)
        #expect(held.releaseAll() == [.key(224, down: false), .button(.left, down: false)])
        #expect(held.releaseAll() == [])
    }

    @Test func accumulatesFractions() {
        var accumulator = IntegerAccumulator()
        #expect(accumulator.add(CGSize(width: 0.6, height: 0)) == nil)
        let step = accumulator.add(CGSize(width: 0.6, height: -1.5))
        #expect(step?.x == 1 && step?.y == -1)
    }
}
