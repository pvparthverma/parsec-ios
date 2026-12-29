import GameController
import SwiftUI
import UIKit
import StreamKit

/// Hosts the stream surface in a view controller, which is what can lock the pointer and quiet the system's edges.
struct StreamSurface: UIViewControllerRepresentable {
    let model: StreamModel

    func makeUIViewController(context: Context) -> StreamViewController { StreamViewController(surface: model.surface) }
    func updateUIViewController(_ controller: StreamViewController, context: Context) {}
}

final class StreamViewController: UIViewController {
    private let surface: StreamSurfaceView
    private var observers: [NSObjectProtocol] = []

    init(surface: StreamSurfaceView) {
        self.surface = surface
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() { view = surface }

    override var prefersPointerLocked: Bool { surface.isRelative }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    /// A swipe from the edge usually means "move the pointer" here, so ask for a second one.
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        surface.onRelativeChange = { [weak self] _ in self?.setNeedsUpdateOfPrefersPointerLocked() }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIPointerLockState.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePointerLock() }
            },
            center.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePointerLock() }
            },
        ]
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        surface.isPointerLocked = false
        updateMouseHandlers()
    }

    private func updatePointerLock() {
        surface.isPointerLocked = view.window?.windowScene?.pointerLockState?.isLocked ?? false
        updateMouseHandlers()
    }

    /// UIKit reports no pointer position while it's locked, so read the mouse directly.
    private func updateMouseHandlers() {
        let isLocked = surface.isPointerLocked
        let surface = surface
        for mouse in GCMouse.mice() {
            guard let input = mouse.mouseInput else { continue }
            input.mouseMovedHandler = isLocked ? { _, x, y in
                MainActor.assumeIsolated { surface.moveLocked(by: CGSize(width: CGFloat(x), height: CGFloat(-y))) }
            } : nil
            let buttons: [(GCControllerButtonInput?, MouseButton)] = [
                (input.leftButton, .left), (input.rightButton, .right), (input.middleButton, .middle),
            ]
            for (element, button) in buttons {
                element?.pressedChangedHandler = isLocked ? { _, _, pressed in
                    MainActor.assumeIsolated { surface.input?.surfaceButton(button, down: pressed) }
                } : nil
            }
        }
    }
}
