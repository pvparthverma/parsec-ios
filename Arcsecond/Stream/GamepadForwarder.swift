import GameController
import StreamKit

/// Sends connected controllers to the PC, where they show up as Xbox pads.
@MainActor
final class GamepadForwarder {
    private static let limit = 4

    private let send: (ControlMessage) -> Void
    private let onChange: (Bool) -> Void
    private var slots: [GCController?] = Array(repeating: nil, count: limit)
    private var axisValues: [Int: [GamepadAxis: Int32]] = [:]
    private var observers: [NSObjectProtocol] = []

    init(send: @escaping (ControlMessage) -> Void, onChange: @escaping (Bool) -> Void) {
        self.send = send
        self.onChange = onChange
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { (note.object as? GCController).map { self?.attach($0) } }
            },
            center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { (note.object as? GCController).map { self?.detach($0) } }
            },
        ]
        GCController.controllers().forEach(attach)
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        slots.compactMap(\.self).forEach(detach)
    }

    private func attach(_ controller: GCController) {
        guard let pad = controller.extendedGamepad, !slots.contains(controller),
              let slot = slots.firstIndex(of: nil) else { return }
        slots[slot] = controller
        controller.playerIndex = GCControllerPlayerIndex(rawValue: slot) ?? .indexUnset

        let id = Int32(slot)
        let buttons: [(GCControllerButtonInput?, GamepadButton)] = [
            (pad.buttonA, .a), (pad.buttonB, .b), (pad.buttonX, .x), (pad.buttonY, .y),
            (pad.buttonOptions, .back), (pad.buttonHome, .guide), (pad.buttonMenu, .start),
            (pad.leftThumbstickButton, .leftStick), (pad.rightThumbstickButton, .rightStick),
            (pad.leftShoulder, .leftShoulder), (pad.rightShoulder, .rightShoulder),
            (pad.dpad.up, .dpadUp), (pad.dpad.down, .dpadDown), (pad.dpad.left, .dpadLeft), (pad.dpad.right, .dpadRight),
        ]
        for (element, button) in buttons {
            // Otherwise iOS takes Menu and Home for itself.
            element?.preferredSystemGestureState = .disabled
            element?.pressedChangedHandler = { [weak self] _, _, pressed in
                MainActor.assumeIsolated { self?.send(.gamepad(id, button: button, down: pressed)) }
            }
        }
        pad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated {
                self?.update(slot, .leftX, x)
                self?.update(slot, .leftY, y)
            }
        }
        pad.rightThumbstick.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated {
                self?.update(slot, .rightX, x)
                // The host reads this stick's vertical axis the other way up.
                self?.update(slot, .rightY, -y)
            }
        }
        pad.leftTrigger.valueChangedHandler = { [weak self] _, value, _ in
            MainActor.assumeIsolated { self?.update(slot, .leftTrigger, value) }
        }
        pad.rightTrigger.valueChangedHandler = { [weak self] _, value, _ in
            MainActor.assumeIsolated { self?.update(slot, .rightTrigger, value) }
        }
        onChange(true)
    }

    private func detach(_ controller: GCController) {
        guard let slot = slots.firstIndex(of: controller) else { return }
        slots[slot] = nil
        axisValues[slot] = nil
        send(.gamepadUnplugged(Int32(slot)))
        onChange(slots.contains { $0 != nil })
    }

    private func update(_ slot: Int, _ axis: GamepadAxis, _ value: Float) {
        let scaled = Int32((max(-1, min(1, value)) * 32767).rounded())
        guard axisValues[slot, default: [:]][axis] != scaled else { return }
        axisValues[slot, default: [:]][axis] = scaled
        send(.gamepad(Int32(slot), axis: axis, value: scaled))
    }
}
