import AVFoundation
import Observation
import StreamKit
import UIKit

/// One open session: the connection, its picture, and everything the controls show.
@MainActor @Observable
final class StreamModel {
    enum State: Equatable {
        case connecting(StreamPhase)
        case streaming
        case reconnecting(attempt: Int)
        case failed(StreamFailure)
    }

    let computer: Computer
    private(set) var state = State.connecting(.contacting)
    private(set) var stats = StreamStats()
    private(set) var displays: [HostDisplay] = []
    private(set) var selectedDisplay: String?
    private(set) var isObscured = false
    private(set) var isInterrupted = false
    private(set) var hasController = false
    private(set) var isKeyboardVisible = false
    private(set) var heldModifiers: Set<Key> = []
    /// There's a picture on screen, even if the connection behind it has gone.
    private(set) var hasStreamed = false
    /// Changes whenever the screen is touched, so the controls know when to fade.
    private(set) var activity = 0

    @ObservationIgnored let surface = StreamSurfaceView()
    @ObservationIgnored private let token: String
    @ObservationIgnored private let endpoints: ParsecEndpoints
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let previews: PreviewStore
    @ObservationIgnored private var link: StreamClient?
    @ObservationIgnored private var held = HeldInput()
    @ObservationIgnored private var gamepads: GamepadForwarder?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var keyRepeat: Task<Void, Never>?
    @ObservationIgnored private var previewTimer: Task<Void, Never>?
    @ObservationIgnored private var attempts = 0
    @ObservationIgnored private var isSuspended = false

    init(computer: Computer, token: String, endpoints: ParsecEndpoints, preferences: Preferences, previews: PreviewStore) {
        self.computer = computer
        self.previews = previews
        self.token = token
        self.endpoints = endpoints
        self.preferences = preferences
        surface.input = self
        applyPreferences()
    }

    // MARK: - Session

    func start() {
        UIApplication.shared.isIdleTimerDisabled = true
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setPreferredIOBufferDuration(0.005)
        try? session.setActive(true)
        gamepads = GamepadForwarder(send: { [weak self] in self?.send($0) }, onChange: { [weak self] in self?.hasController = $0 })
        attempts = 0
        connect()
    }

    func stop() {
        retry?.cancel()
        disconnect()
        gamepads = nil
        surface.resignFirstResponder()
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func tryAgain() {
        attempts = 0
        connect()
    }

    /// iOS cuts network access soon after an app leaves the screen, so end the
    /// session cleanly instead of leaving the PC waiting for a dead connection.
    func suspend() {
        guard !isSuspended else { return }
        if case .failed = state { return }
        isSuspended = true
        retry?.cancel()
        disconnect()
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        attempts = 0
        connect()
    }

    private func connect() {
        disconnect()
        state = hasStreamed ? .reconnecting(attempt: max(attempts, 1)) : .connecting(.contacting)
        isInterrupted = false
        isObscured = false

        let renderer = surface.renderer
        let client = StreamClient(token: token, computerID: computer.id, quality: preferences.quality, endpoints: endpoints) { sample in
            renderer.show(sample)
        }
        renderer.onNeedsKeyframe = { [weak client] in client?.requestKeyframe() }
        client.onEvent = { [weak self, weak client] event in
            guard let self, let client, link === client else { return }
            handle(event)
        }
        client.setVolume(preferences.isMuted ? 0 : 1)
        link = client
        client.start()
    }

    private func disconnect() {
        previewTimer?.cancel()
        savePreview()
        releaseEverything()
        link?.stop()
        link = nil
    }

    private func handle(_ event: StreamEvent) {
        switch event {
        case .phase(.streaming):
            hasStreamed = true
            attempts = 0
            state = .streaming
            keepPreviewCurrent()
        case .phase(let phase):
            if !hasStreamed { state = .connecting(phase) }
        case .videoSize(let size): surface.setVideoSize(size)
        case .cursor(let cursor): surface.updateCursor(cursor)
        case .obscured(let isObscured):
            self.isObscured = isObscured
            if isObscured { releaseEverything() }
        case .displays(let displays, let selected):
            self.displays = displays
            selectedDisplay = selected
        case .interrupted(let isInterrupted): self.isInterrupted = isInterrupted
        case .stats(let stats): self.stats = stats
        case .ended(let failure): ended(failure)
        }
    }

    private func ended(_ failure: StreamFailure) {
        link = nil
        held = HeldInput()
        let delays: [Duration] = [.seconds(1), .seconds(3), .seconds(6)]
        // Only a session that worked is worth resuming without being asked.
        guard hasStreamed, failure.isTransient, attempts < delays.count else {
            state = .failed(failure)
            surface.resignFirstResponder()
            return
        }
        let delay = delays[attempts]
        attempts += 1
        state = .reconnecting(attempt: attempts)
        retry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }

    // MARK: - Preview

    private func savePreview() {
        // A secure screen or a dropped connection leaves nothing worth keeping.
        guard preferences.showsPreviews, state == .streaming, !isObscured, let picture = surface.renderer.currentPicture() else { return }
        previews.save(picture, for: computer.id)
    }

    /// Saves now and then as well as on leaving, in case the app is closed mid-session.
    private func keepPreviewCurrent() {
        previewTimer?.cancel()
        previewTimer = Task { [weak self] in
            var delay = Duration.seconds(2)
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.savePreview()
                delay = .seconds(60)
            }
        }
    }

    // MARK: - Controls

    func applyPreferences() {
        surface.touchMode = preferences.touchMode
        surface.sensitivity = preferences.sensitivity
        link?.setVolume(preferences.isMuted ? 0 : 1)
        link?.apply(preferences.quality)
    }

    func select(_ display: HostDisplay) {
        selectedDisplay = display.id
        link?.select(displayID: display.id)
    }

    func toggleKeyboard() {
        if surface.isFirstResponder { surface.resignFirstResponder() } else { surface.becomeFirstResponder() }
    }

    func keyboardChanged(isVisible: Bool) { isKeyboardVisible = isVisible }

    func toggleModifier(_ key: Key) {
        if heldModifiers.remove(key) == nil {
            heldModifiers.insert(key)
            press(key.rawValue, down: true)
        } else {
            press(key.rawValue, down: false)
        }
    }

    /// Presses several keys together, then lets go in reverse order.
    func chord(_ keys: [Key]) {
        chord(keys.map(\.rawValue))
    }

    func chord(_ codes: [Int32]) {
        for code in codes { press(code, down: true) }
        for code in codes.reversed() { press(code, down: false) }
        releaseModifiers()
    }

    func type(_ text: String) {
        for character in text {
            guard let stroke = Keystroke(typing: character) else { continue }
            // A held Shift from the key bar already does this job.
            let needsShift = stroke.shift && !heldModifiers.contains(.shift)
            if needsShift { press(Key.shift.rawValue, down: true) }
            press(stroke.code, down: true)
            press(stroke.code, down: false)
            if needsShift { press(Key.shift.rawValue, down: false) }
        }
        releaseModifiers()
    }

    /// Key bar modifiers apply to the next key only.
    private func releaseModifiers() {
        for key in heldModifiers { press(key.rawValue, down: false) }
        heldModifiers.removeAll()
    }

    private func press(_ code: Int32, down: Bool) {
        if let message = held.key(code, down: down) { send(message) }
    }

    private func send(_ message: ControlMessage) {
        guard !isObscured else { return }
        link?.send(message)
    }

    private func releaseEverything() {
        keyRepeat?.cancel()
        surface.cancelTouches()
        held.releaseAll().forEach { link?.send($0) }
        heldModifiers.removeAll()
    }
}

// MARK: - Input from the surface

extension StreamModel: StreamSurfaceInput {
    func surfaceSend(_ message: ControlMessage) { send(message) }

    func surfaceButton(_ button: MouseButton, down: Bool) {
        if let message = held.button(button, down: down) { send(message) }
        if !down { releaseModifiers() }
    }

    func surfaceScroll(_ delta: CGSize) {
        let direction: CGFloat = preferences.naturalScrolling ? 1 : -1
        surface.sendScroll(CGSize(width: -delta.width * direction, height: delta.height * direction))
    }

    /// Hardware keys, including auto-repeat, which iOS doesn't provide for raw key events.
    func surfaceKey(_ code: Int32, down: Bool) {
        keyRepeat?.cancel()
        press(code, down: down)
        guard down, code < Key.control.rawValue else {
            if !down, code < Key.control.rawValue { releaseModifiers() }
            return
        }
        keyRepeat = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            while !Task.isCancelled {
                self?.press(code, down: true)
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func surfaceType(_ text: String) { type(text) }
    func surfaceDeleteBackward() { chord([Key.backspace.rawValue] as [Int32]) }
    func surfaceToggleKeyboard() { toggleKeyboard() }
    func surfaceTouched() { activity &+= 1 }
}
