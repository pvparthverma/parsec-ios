import AVFoundation
import StreamKit
import UIKit

@MainActor
protocol StreamSurfaceInput: AnyObject {
    func surfaceSend(_ message: ControlMessage)
    func surfaceButton(_ button: MouseButton, down: Bool)
    func surfaceScroll(_ delta: CGSize)
    func surfaceKey(_ code: Int32, down: Bool)
    func surfaceType(_ text: String)
    func surfaceDeleteBackward()
    func surfaceToggleKeyboard()
    func surfaceTouched()
}

/// Shows the PC's picture and turns touches, pointers and keys into input for it.
final class StreamSurfaceView: UIView {
    weak var input: StreamSurfaceInput?
    let renderer: FrameRenderer

    var touchMode: TouchMode {
        get { interpreter.mode }
        set {
            cancelTouches()
            interpreter.mode = newValue
        }
    }
    var sensitivity: Double = 1 { didSet { acceleration.sensitivity = sensitivity } }
    /// The host asked for relative motion, as games do.
    private(set) var isRelative = false {
        didSet { if isRelative != oldValue { onRelativeChange?(isRelative) } }
    }
    var onRelativeChange: ((Bool) -> Void)?
    var isPointerLocked = false

    private let videoView = VideoView()
    private let cursorView = UIImageView(image: .defaultCursor)
    private var cursorHotspot = CGPoint(x: 1, y: 1)
    private var cursorScalesWithVideo = false
    private var isCursorHidden = false

    private var viewport = Viewport()
    private var interpreter = TouchInterpreter(mode: .trackpad)
    private var acceleration = PointerAcceleration()
    private var motion = IntegerAccumulator()
    private var wheel = IntegerAccumulator()
    private var fingerIDs: [ObjectIdentifier: Int] = [:]
    private var nextFingerID = 0
    private var pointerButtons: Set<MouseButton> = []
    private var holdTimer: Timer?
    private var lastLocalMove: TimeInterval = 0
    /// Pointer position in stream pixels, kept fractional so slow movement isn't lost.
    private var pointer = CGPoint.zero
    private var hasPlacedPointer = false
    private let holdHaptic = UIImpactFeedbackGenerator(style: .medium)
    private let clickHaptic = UIImpactFeedbackGenerator(style: .light)

    init() {
        renderer = FrameRenderer(layer: videoView.displayLayer)
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        isMultipleTouchEnabled = true
        videoView.isUserInteractionEnabled = false
        cursorView.isHidden = true
        cursorView.layer.magnificationFilter = .linear
        addSubview(videoView)
        addSubview(cursorView)

        addInteraction(UIPointerInteraction(delegate: self))
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered)))
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []
        addGestureRecognizer(scroll)

        isAccessibilityElement = true
        accessibilityLabel = "Remote screen"
        accessibilityTraits = .allowsDirectInteraction
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard viewport.container != bounds.size else { return }
        viewport.container = bounds.size
        viewport.constrain()
        updateFrames()
    }

    func setVideoSize(_ size: CGSize) {
        guard size != viewport.video else { return }
        viewport.video = size
        viewport.resetZoom()
        pointer = hasPlacedPointer ? viewport.clamp(pointer) : CGPoint(x: size.width / 2, y: size.height / 2)
        updateFrames()
    }

    /// Space taken up by the on-screen keyboard and key bar.
    func setBottomInset(_ inset: CGFloat) {
        guard inset != viewport.bottomInset else { return }
        viewport.bottomInset = inset
        if inset > 0 { viewport.reveal(pointer) } else { viewport.constrain() }
        UIView.animate(withDuration: 0.25) { self.updateFrames() }
    }

    func resetZoom() {
        viewport.resetZoom()
        UIView.animate(withDuration: 0.25) { self.updateFrames() }
    }

    private func updateFrames() {
        videoView.frame = viewport.videoFrame
        updateCursorFrame()
    }

    // MARK: - Cursor

    func updateCursor(_ update: CursorUpdate) {
        isRelative = update.isRelative
        isCursorHidden = update.isHidden || update.isRelative
        if let data = update.image, let image = UIImage(cursorData: data, width: update.width, height: update.height) {
            cursorView.image = image
            cursorHotspot = CGPoint(x: update.hotX, y: update.hotY)
            cursorScalesWithVideo = true
        }
        // Follow the PC's own mouse, but not echoes of movement that just came from here.
        let isIdle = CACurrentMediaTime() - lastLocalMove > 0.25
        let position = CGPoint(x: update.x, y: update.y)
        if isIdle, !update.isHidden, !update.isRelative, position != .zero, viewport.clamp(position) == position {
            pointer = position
            hasPlacedPointer = true
        }
        updateCursorFrame()
    }

    private func updateCursorFrame() {
        cursorView.isHidden = isCursorHidden || !viewport.isReady
        guard let image = cursorView.image else { return }
        // Follow the picture's scale, but stay big enough to find on a phone.
        let natural = cursorScalesWithVideo ? viewport.scale : 1
        let factor = max(natural, 18 / max(image.size.height, 1))
        let position = viewport.viewPoint(for: pointer)
        cursorView.frame = CGRect(
            x: position.x - cursorHotspot.x * factor, y: position.y - cursorHotspot.y * factor,
            width: image.size.width * factor, height: image.size.height * factor)
    }

    private func movePointer(to position: CGPoint) {
        guard viewport.isReady else { return }
        lastLocalMove = CACurrentMediaTime()
        pointer = viewport.clamp(position)
        hasPlacedPointer = true
        input?.surfaceSend(.move(toX: Int32(pointer.x.rounded()), y: Int32(pointer.y.rounded())))
        if viewport.zoom > 1 || viewport.bottomInset > 0, touchMode == .trackpad {
            viewport.reveal(pointer)
            updateFrames()
        } else {
            updateCursorFrame()
        }
    }

    private func movePointer(by delta: CGSize) {
        if isRelative {
            if let step = motion.add(delta) { input?.surfaceSend(.move(byX: step.x, y: step.y)) }
        } else {
            // A finger covers the same share of the picture at any zoom level.
            movePointer(to: CGPoint(x: pointer.x + delta.width / viewport.scale, y: pointer.y + delta.height / viewport.scale))
        }
    }

    /// Movement from a locked mouse, which bypasses touch handling.
    func moveLocked(by delta: CGSize) {
        if let step = motion.add(CGSize(width: delta.width * sensitivity, height: delta.height * sensitivity)) {
            input?.surfaceSend(.move(byX: step.x, y: step.y))
        }
    }

    func sendScroll(_ delta: CGSize) {
        // Windows counts 120 units per wheel notch. This makes content track the finger closely.
        if let step = wheel.add(CGSize(width: delta.width * 2, height: delta.height * 2)) {
            input?.surfaceSend(.wheel(x: step.x, y: step.y))
        }
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        input?.surfaceTouched()
        for touch in touches {
            if touch.type == .indirectPointer {
                pointerPressed(touch, event)
            } else {
                let id = nextFingerID
                nextFingerID += 1
                fingerIDs[ObjectIdentifier(touch)] = id
                if fingerIDs.count == 1 { acceleration.reset() }
                perform(interpreter.began(id, at: touch.location(in: self), time: touch.timestamp), at: touch.timestamp)
            }
        }
        scheduleHold()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if touch.type == .indirectPointer {
                movePointer(to: viewport.streamPoint(at: touch.location(in: self)))
                continue
            }
            guard let id = fingerIDs[ObjectIdentifier(touch)] else { continue }
            // Coalesced touches keep fast strokes smooth on 120 Hz screens.
            for sample in event?.coalescedTouches(for: touch) ?? [touch] {
                perform(interpreter.moved(id, to: sample.location(in: self), time: sample.timestamp), at: sample.timestamp)
            }
        }
        scheduleHold()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if touch.type == .indirectPointer {
                releasePointerButtons()
            } else if let id = fingerIDs.removeValue(forKey: ObjectIdentifier(touch)) {
                perform(interpreter.ended(id, at: touch.location(in: self), time: touch.timestamp), at: touch.timestamp)
            }
        }
        scheduleHold()
        input?.surfaceTouched()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancelTouches() }

    func cancelTouches() {
        fingerIDs.removeAll()
        releasePointerButtons()
        perform(interpreter.cancelled(), at: CACurrentMediaTime())
        scheduleHold()
    }

    private func scheduleHold() {
        holdTimer?.invalidate()
        holdTimer = nil
        guard let deadline = interpreter.holdDeadline else { return }
        holdHaptic.prepare()
        let delay = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        holdTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.perform(self.interpreter.holdElapsed(), at: ProcessInfo.processInfo.systemUptime)
            }
        }
    }

    private func perform(_ actions: [TouchInterpreter.Action], at time: TimeInterval) {
        for action in actions {
            switch action {
            case .moveBy(let delta): movePointer(by: acceleration.apply(delta, time: time))
            case .moveTo(let point): movePointer(to: viewport.streamPoint(at: point))
            case .press(let button):
                if touchMode == .trackpad, !hasPlacedPointer { movePointer(to: pointer) }
                input?.surfaceButton(button, down: true)
                clickHaptic.impactOccurred(intensity: 0.6)
            case .release(let button): input?.surfaceButton(button, down: false)
            case .scroll(let delta): input?.surfaceScroll(delta)
            case .zoom(let factor, let center):
                viewport.setZoom(viewport.zoom * factor, around: center)
                updateFrames()
            case .pan(let delta):
                viewport.pan(by: delta)
                updateFrames()
            case .toggleKeyboard: input?.surfaceToggleKeyboard()
            case .holdFeedback: holdHaptic.impactOccurred()
            }
        }
    }

    // MARK: - Mouse and trackpad

    private func pointerPressed(_ touch: UITouch, _ event: UIEvent?) {
        guard !isPointerLocked else { return }
        movePointer(to: viewport.streamPoint(at: touch.location(in: self)))
        let mask = event?.buttonMask ?? .primary
        let button: MouseButton = mask.contains(.secondary) ? .right : mask.contains(.button(3)) ? .middle : .left
        pointerButtons.insert(button)
        input?.surfaceButton(button, down: true)
    }

    private func releasePointerButtons() {
        for button in pointerButtons { input?.surfaceButton(button, down: false) }
        pointerButtons.removeAll()
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        guard !isPointerLocked, recognizer.state == .began || recognizer.state == .changed else { return }
        movePointer(to: viewport.streamPoint(at: recognizer.location(in: self)))
    }

    @objc private func scrolled(_ recognizer: UIPanGestureRecognizer) {
        let delta = recognizer.translation(in: self)
        recognizer.setTranslation(.zero, in: self)
        // iOS has already applied the scroll direction chosen in Settings.
        sendScroll(CGSize(width: -delta.x, height: delta.y))
    }

    // MARK: - Hardware keyboard

    override var canBecomeFirstResponder: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        forward(presses, down: true) { super.pressesBegan($0, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        forward(presses, down: false) { super.pressesEnded($0, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        forward(presses, down: false) { super.pressesCancelled($0, with: event) }
    }

    private func forward(_ presses: Set<UIPress>, down: Bool, unhandled: (Set<UIPress>) -> Void) {
        let other = presses.filter { $0.key == nil }
        for key in presses.compactMap(\.key) { input?.surfaceKey(Int32(key.keyCode.rawValue), down: down) }
        if !other.isEmpty { unhandled(other) }
    }

    // Keep iOS from correcting or completing what's typed.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var inlinePredictionType: UITextInlinePredictionType = .no
    var keyboardType: UIKeyboardType = .asciiCapable
    var keyboardAppearance: UIKeyboardAppearance = .dark
}

extension StreamSurfaceView: UIKeyInput {
    // Always true, so the delete key keeps working.
    var hasText: Bool { true }
    func insertText(_ text: String) { input?.surfaceType(text) }
    func deleteBackward() { input?.surfaceDeleteBackward() }
}

extension StreamSurfaceView: UIPointerInteractionDelegate {
    /// The PC draws its own cursor.
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? { .hidden() }
}

private final class VideoView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        displayLayer.videoGravity = .resize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

private extension UIImage {
    /// Hosts send PNG. Raw RGBA is accepted too, since the native protocol uses it.
    convenience init?(cursorData data: Data, width: Int, height: Int) {
        if let image = UIImage(data: data, scale: 1)?.cgImage {
            self.init(cgImage: image, scale: 1, orientation: .up)
            return
        }
        guard width > 0, height > 0, width <= 512, height <= 512, data.count == width * height * 4,
              let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        self.init(cgImage: image, scale: 1, orientation: .up)
    }

    /// Shown until the PC sends its own.
    static let defaultCursor: UIImage = {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 1.5, y: 1.5))
        for point in [(1.5, 18), (5.8, 14), (8.8, 20.5), (11.8, 19.2), (8.9, 12.9), (14.6, 12.6)] {
            path.addLine(to: CGPoint(x: point.0, y: point.1))
        }
        path.close()
        path.lineJoinStyle = .round
        path.lineWidth = 1.5
        return UIGraphicsImageRenderer(size: CGSize(width: 17, height: 23)).image { _ in
            UIColor.white.setFill()
            UIColor.black.setStroke()
            path.fill()
            path.stroke()
        }
    }()
}
