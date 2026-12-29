import StreamKit
import SwiftUI

struct StreamScreen: View {
    let model: StreamModel
    let close: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(Preferences.self) private var preferences
    @Environment(\.scenePhase) private var scenePhase
    @State private var keyBarHeight: CGFloat = 0
    @State private var isPanelOpen = false

    var body: some View {
        ZStack {
            StreamSurface(model: model).ignoresSafeArea().ignoresSafeArea(.keyboard)

            if model.state == .streaming {
                overlays
            } else {
                ConnectionStatus(model: model, close: leave).transition(.opacity)
            }
        }
        .background(.black)
        .environment(\.colorScheme, .dark)
        .persistentSystemOverlays(.hidden)
        .statusBarHidden()
        .animation(.smooth, value: model.state)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: model.suspend()
            case .active: model.resume()
            default: break
            }
        }
        .onChange(of: model.state) { _, state in if state != .streaming { isPanelOpen = false } }
        .onChange(of: preferences.quality) { model.applyPreferences() }
        .onChange(of: preferences.touchMode) { model.applyPreferences() }
        .onChange(of: preferences.isMuted) { model.applyPreferences() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { keyboardMoved($0) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            model.keyboardChanged(isVisible: false)
            model.surface.setBottomInset(0)
        }
    }

    @ViewBuilder private var overlays: some View {
        VStack(spacing: 10) {
            if model.isInterrupted { Banner(symbol: "wifi.exclamationmark", text: "Connection is unstable") }
            if model.isObscured {
                Banner(symbol: "lock.display", text: "Windows is showing a secure screen. Respond to it on the PC.")
            }
            if preferences.showsStats, !isPanelOpen { StatsPill(stats: model.stats) }
            Spacer()
            if model.isKeyboardVisible {
                KeyBar(model: model)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keyBarHeight = $0 }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.vertical, 8)
        .animation(.smooth, value: model.isKeyboardVisible)
        .animation(.smooth, value: model.isInterrupted)
        .animation(.smooth, value: model.isObscured)

        SessionControls(model: model, isOpen: $isPanelOpen, close: leave)
    }

    private func leave() {
        let expired = model.state == .failed(.sessionExpired)
        close()
        if expired { app.sessionExpired() }
    }

    private func keyboardMoved(_ notification: Notification) {
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let window = model.surface.window else { return }
        let covered = max(0, window.bounds.maxY - window.convert(frame, from: nil).minY)
        guard covered > 0 else { return }
        model.keyboardChanged(isVisible: true)
        model.surface.setBottomInset(covered + max(keyBarHeight, 56) + 16)
    }
}

/// Shown until there's a picture, and whenever there stops being one.
private struct ConnectionStatus: View {
    let model: StreamModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            switch model.state {
            case .failed(let failure):
                let text = failure.explanation(for: model.computer.name)
                Image(systemName: "wifi.exclamationmark").font(.system(size: 44, weight: .light)).foregroundStyle(.white.opacity(0.75))
                message(text.title, text.detail)
                HStack(spacing: 12) {
                    Button("Close", action: close).buttonStyle(.glass).controlSize(.large).foregroundStyle(.white)
                    if failure != .sessionExpired {
                        Button("Try again") { model.tryAgain() }.primaryAction()
                    }
                }
            case .reconnecting(let attempt):
                ProgressView().controlSize(.large)
                message("Reconnecting to \(model.computer.name)", attempt > 1 ? "Attempt \(attempt)" : "Picking up where you left off")
                Button("Stop", action: close).buttonStyle(.glass).controlSize(.large).foregroundStyle(.white)
            case .connecting(let phase):
                ProgressView().controlSize(.large)
                message(model.computer.name, phase.description(for: model.computer.name))
                Button("Cancel", action: close).buttonStyle(.glass).controlSize(.large).foregroundStyle(.white)
            case .streaming:
                EmptyView()
            }
        }
        .padding(28)
        .frame(maxWidth: 380)
        .glassEffect(.overPicture, in: .rect(cornerRadius: 36))
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // After a drop, the last picture stays in place behind the message.
            if model.hasStreamed {
                Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            } else {
                SkyBackdrop()
            }
        }
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.title2.weight(.semibold))
            Text(detail).foregroundStyle(.white.opacity(0.75)).contentTransition(.opacity)
        }
        .multilineTextAlignment(.center)
    }
}

private struct Banner: View {
    let symbol: String
    let text: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassEffect(.overPicture)
            .padding(.horizontal, 72)
            .transition(.move(edge: .top).combined(with: .opacity))
    }
}

private struct StatsPill: View {
    let stats: StreamStats

    var body: some View {
        Text(summary)
            .font(.footnote.monospacedDigit())
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.overPicture)
            .allowsHitTesting(false)
    }

    private var summary: String {
        var parts = ["\(stats.framesPerSecond) fps", stats.megabitsPerSecond.formatted(.number.precision(.fractionLength(1))) + " Mbps"]
        if let roundTrip = stats.roundTrip { parts.append(roundTrip < 1 ? "<1 ms" : "\(Int(roundTrip.rounded())) ms") }
        if let codec = stats.codec { parts.append(codec == .hevc ? "HEVC" : "H.264") }
        return parts.joined(separator: "  ·  ")
    }
}
