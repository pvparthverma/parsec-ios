import StreamKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Preferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsSignOut = false

    var body: some View {
        @Bindable var preferences = preferences
        NavigationStack {
            Form {
                Section {
                    Picker("Touch controls", selection: $preferences.touchMode) {
                        Text("Trackpad").tag(TouchMode.trackpad)
                        Text("Direct").tag(TouchMode.direct)
                    }
                    LabeledContent("Pointer speed") {
                        Slider(value: $preferences.sensitivity, in: 0.4...2.5) { Text("Pointer speed") }
                            .frame(maxWidth: 180)
                    }
                    .disabled(preferences.touchMode == .direct)
                    Toggle("Natural scrolling", isOn: $preferences.naturalScrolling)
                } header: {
                    Text("Touch")
                } footer: {
                    Text(preferences.touchMode == .trackpad
                        ? "Slide anywhere to move the pointer, and tap to click. Tap then drag, or press and hold, to drag things."
                        : "Tap something to click it. Press and hold to right-click.")
                }

                Section {
                    QualityPickers(quality: $preferences.quality)
                } header: {
                    Text("Picture")
                } footer: {
                    Text("HEVC looks sharper at the same bandwidth, but older graphics cards can't produce it.")
                }

                Section("During a session") {
                    Toggle("Show connection stats", isOn: $preferences.showsStats)
                    NavigationLink("Gestures") { GestureGuide() }
                }

                Section {
                    Toggle("Show screen previews", isOn: $preferences.showsPreviews)
                        .onChange(of: preferences.showsPreviews) { _, isOn in if !isOn { app.previews.removeAll() } }
                } footer: {
                    Text("Keeps a picture of each PC's screen from your last visit, on this device only. Turning this off deletes them.")
                }

                Section {
                    if let account = app.account { LabeledContent("Signed in as", value: account.name) }
                    Button("Sign out", role: .destructive) { confirmsSignOut = true }
                        .confirmationDialog("Sign out of Parsec on this device?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                            Button("Sign out", role: .destructive) {
                                dismiss()
                                app.signOut()
                            }
                        }
                } header: {
                    Text("Account")
                } footer: {
                    Text("Arcsecond is an independent app and isn't affiliated with Parsec.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark", role: .confirm) { dismiss() }
                }
            }
        }
    }
}

/// Shared by Settings and the in-session panel.
struct QualityPickers: View {
    @Binding var quality: StreamQuality

    private static let resolutions = [(1280, 720), (1920, 1080), (2560, 1440), (3840, 2160)].map(StreamResolution.init)

    var body: some View {
        Picker("Bandwidth", selection: $quality.bitrate) {
            ForEach([5, 10, 15, 25, 35, 50], id: \.self) { Text("\($0) Mbps").tag($0) }
        }
        Picker("Frame rate", selection: $quality.framesPerSecond) {
            ForEach([30, 60, 120], id: \.self) { Text("\($0) fps").tag($0) }
        }
        Picker("Resolution", selection: $quality.resolution) {
            Text("Same as PC").tag(StreamResolution?.none)
            ForEach(Self.resolutions, id: \.self) { Text(verbatim: "\($0.width) × \($0.height)").tag(Optional($0)) }
        }
        Picker("Video format", selection: $quality.codec) {
            Text("H.264").tag(VideoCodec.h264)
            Text("HEVC").tag(VideoCodec.hevc)
        }
    }
}

struct GestureGuide: View {
    var body: some View {
        List {
            Section("Trackpad") {
                row("hand.point.up.left", "Click", "Tap")
                row("hand.draw", "Drag", "Tap then slide, or press and hold")
            }
            Section("Direct") {
                row("hand.tap", "Click", "Tap the item")
                row("cursorarrow.click.2", "Right-click", "Press and hold")
                row("hand.draw", "Drag", "Slide the item")
            }
            Section("Both") {
                row("cursorarrow.click.2", "Right-click", "Tap with two fingers")
                row("arrow.up.and.down", "Scroll", "Slide two fingers")
                row("plus.magnifyingglass", "Zoom", "Pinch")
                row("keyboard", "Keyboard", "Tap with three fingers")
            }
        }
        .navigationTitle("Gestures")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ symbol: String, _ title: String, _ gesture: String) -> some View {
        LabeledContent { Text(gesture) } label: { Label(title, systemImage: symbol) }
    }
}
