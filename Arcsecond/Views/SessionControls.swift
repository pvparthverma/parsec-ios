import StreamKit
import SwiftUI

/// A small glass button that opens into the session panel. Drag it to any corner that's out of the way.
struct SessionControls: View {
    let model: StreamModel
    @Binding var isOpen: Bool
    let close: () -> Void

    @Environment(Preferences.self) private var preferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glass
    @State private var isFaded = false
    @State private var drag = CGSize.zero
    @State private var area = CGSize.zero

    /// The keyboard would cover a bottom corner, so move up while it's showing.
    private var corner: Preferences.Corner {
        model.isKeyboardVisible ? preferences.controlsCorner.atTop : preferences.controlsCorner
    }

    var body: some View {
        ZStack(alignment: corner.alignment) {
            if isOpen {
                Color.clear.contentShape(.rect).onTapGesture { setOpen(false) }.accessibilityHidden(true)
            }
            GlassEffectContainer(spacing: 20) {
                if isOpen {
                    panel
                        // Taps between the controls shouldn't reach the area behind, which closes the panel.
                        .contentShape(.rect(cornerRadius: 34))
                        .onTapGesture {}
                        .glassEffect(.overPicture, in: .rect(cornerRadius: 34))
                        .glassEffectID("controls", in: glass)
                } else {
                    openButton
                        .glassEffect(.overPicture.interactive(), in: .circle)
                        .glassEffectID("controls", in: glass)
                }
            }
            .offset(drag)
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: corner.alignment)
        .animation(reduceMotion ? nil : .smooth, value: corner)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { area = $0 }
        .ignoresSafeArea(.keyboard)
        .task(id: FadeTrigger(activity: model.activity, isOpen: isOpen)) {
            isFaded = false
            guard !isOpen else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.6)) { isFaded = true } }
        }
    }

    private struct FadeTrigger: Equatable {
        let activity: Int
        let isOpen: Bool
    }

    private var openButton: some View {
        Image(systemName: "slider.horizontal.3")
            .font(.title3.weight(.medium))
            .frame(width: 52, height: 52)
            .contentShape(.circle)
            .opacity(isFaded ? 0.45 : 1)
            .onTapGesture { setOpen(true) }
            .gesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .onChanged { drag = $0.translation }
                    .onEnded(drop)
            )
            .accessibilityElement()
            .accessibilityLabel("Session controls")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { setOpen(true) }
    }

    private func drop(_ value: DragGesture.Value) {
        let start = corner.point(in: area)
        let end = CGPoint(x: start.x + value.predictedEndTranslation.width, y: start.y + value.predictedEndTranslation.height)
        let nearest = Preferences.Corner.allCases.min {
            $0.point(in: area).distance(to: end) < $1.point(in: area).distance(to: end)
        }
        withAnimation(reduceMotion ? nil : .bouncy) {
            if let nearest { preferences.controlsCorner = nearest }
            drag = .zero
        }
    }

    private func setOpen(_ open: Bool) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .bouncy(duration: 0.4)) { isOpen = open }
    }

    // MARK: - Panel

    private var panel: some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.computer.name).font(.headline).lineLimit(1)
                    Text(status).font(.subheadline.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
                }
                Spacer()
                Button("Close controls", systemImage: "xmark") { setOpen(false) }
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            ViewThatFits(in: .vertical) {
                options
                ScrollView { options }.scrollIndicatorsFlash(onAppear: true)
            }
            // The top and bottom stay outside the scrolling part, so closing and leaving are always one tap away.
            Button(role: .destructive, action: close) {
                Label("Disconnect", systemImage: "xmark.circle").labelStyle(.titleAndIcon).fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(.red)
        }
        .labelStyle(RowLabelStyle())
        .padding(18)
        .frame(width: 304)
    }

    private var options: some View {
        @Bindable var preferences = preferences
        return VStack(spacing: 14) {
            HStack(spacing: 10) {
                tile("Keyboard", "keyboard", isOn: model.isKeyboardVisible) {
                    setOpen(false)
                    model.toggleKeyboard()
                }
                tile(
                    preferences.touchMode == .trackpad ? "Trackpad" : "Direct",
                    preferences.touchMode == .trackpad ? "rectangle.and.hand.point.up.left" : "hand.tap", isOn: false
                ) {
                    preferences.touchMode = preferences.touchMode == .trackpad ? .direct : .trackpad
                }
                tile(preferences.isMuted ? "Muted" : "Sound", preferences.isMuted ? "speaker.slash" : "speaker.wave.2", isOn: false) {
                    preferences.isMuted.toggle()
                }
                tile("Fit", "arrow.down.right.and.arrow.up.left", isOn: false) { model.surface.resetZoom() }
            }

            VStack(spacing: 0) {
                if model.displays.count > 1 {
                    menuRow("Display", "display.2", value: model.displays.first { $0.id == model.selectedDisplay }?.name) {
                        ForEach(model.displays) { display in
                            Button { model.select(display) } label: {
                                if display.id == model.selectedDisplay { Label(display.name, systemImage: "checkmark") } else { Text(display.name) }
                            }
                        }
                    }
                    Divider()
                }
                menuRow("Picture", "sparkles.tv", value: "\(preferences.quality.bitrate) Mbps") {
                    QualityPickers(quality: $preferences.quality).pickerStyle(.menu)
                }
                Divider()
                menuRow("Shortcuts", "command", value: nil) { ShortcutButtons(model: model) }
                Divider()
                Toggle(isOn: $preferences.showsStats) { Label("Stats", systemImage: "gauge.with.dots.needle.50percent") }
                    .frame(minHeight: 50)
                    .padding(.trailing, 3)
            }
        }
    }

    private var status: String {
        var parts = ["\(model.stats.framesPerSecond) fps"]
        if let roundTrip = model.stats.roundTrip { parts.append(roundTrip < 1 ? "<1 ms" : "\(Int(roundTrip.rounded())) ms") }
        if model.hasController { parts.append("Controller") }
        return parts.joined(separator: " · ")
    }

    private func tile(_ title: String, _ symbol: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title3).frame(height: 24).contentTransition(.symbolEffect(.replace))
                Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(isOn ? Color.onSignal : .primary)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(isOn ? AnyShapeStyle(Color.signal) : AnyShapeStyle(.white.opacity(0.12)), in: .rect(cornerRadius: 18))
            .contentShape(.rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }

    private func menuRow<Content: View>(
        _ title: String, _ symbol: String, value: String?, @ViewBuilder content: () -> Content
    ) -> some View {
        Menu(content: content) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if let value { Text(value).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
                Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(.white.opacity(0.7))
            }
            .frame(minHeight: 50)
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .menuOrder(.fixed)
    }
}

/// Gives every icon the same width, so the titles line up.
private struct RowLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon.frame(width: 28)
            configuration.title
        }
    }
}

/// Key combinations iOS keeps for itself or that are awkward to type.
struct ShortcutButtons: View {
    let model: StreamModel

    var body: some View {
        Button("Task Manager") { model.chord([.control, .shift, .escape]) }
        Button("Ctrl + Alt + Delete") { model.chord([.control, .alt, .delete]) }
        Button("Switch window") { model.chord([.alt, .tab]) }
        Button("Close window") { model.chord([.alt, .f4]) }
        Button("Show desktop") { model.chord([Key.windows.rawValue, 7]) }
        Button("Lock PC") { model.chord([Key.windows.rawValue, 15]) }
    }
}

private extension Preferences.Corner {
    var alignment: Alignment {
        switch self {
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }

    var atTop: Self {
        switch self {
        case .topLeading, .bottomLeading: .topLeading
        case .topTrailing, .bottomTrailing: .topTrailing
        }
    }

    func point(in size: CGSize) -> CGPoint {
        CGPoint(
            x: self == .topLeading || self == .bottomLeading ? 0 : size.width,
            y: self == .topLeading || self == .topTrailing ? 0 : size.height)
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}
