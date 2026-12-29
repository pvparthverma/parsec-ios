import StreamKit
import SwiftUI

/// The PC keys that the iOS keyboard leaves out.
struct KeyBar: View {
    let model: StreamModel

    private static let functionKeys: [Key] = [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]

    var body: some View {
        HStack(spacing: 6) {
            keys
            Button { model.toggleKeyboard() } label: { cap { Image(systemName: "keyboard.chevron.compact.down") } }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide keyboard")
        }
        .padding(.trailing, 12)
    }

    private var keys: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    key("esc", .escape)
                    key("tab", .tab)
                    modifier("ctrl", .control, spoken: "Control")
                    modifier("alt", .alt, spoken: "Alt")
                    modifier("shift", .shift, spoken: "Shift")
                    modifier("win", .windows, spoken: "Windows")
                    symbol("arrow.left", .left, "Left arrow")
                    symbol("arrow.down", .down, "Down arrow")
                    symbol("arrow.up", .up, "Up arrow")
                    symbol("arrow.right", .right, "Right arrow")
                    key("del", .delete)
                    key("home", .home)
                    key("end", .end)
                    key("pg up", .pageUp)
                    key("pg dn", .pageDown)
                    Menu {
                        ForEach(Array(Self.functionKeys.enumerated()), id: \.offset) { index, key in
                            Button("F\(index + 1)") { model.chord([key]) }
                        }
                    } label: {
                        cap { Text("F1–12") }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.leading, 12)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
    }

    private func key(_ title: String, _ key: Key) -> some View {
        Button { model.chord([key]) } label: { cap { Text(title) } }.buttonStyle(.plain)
    }

    private func symbol(_ name: String, _ key: Key, _ label: String) -> some View {
        Button { model.chord([key]) } label: { cap { Image(systemName: name) } }
            .buttonStyle(.plain)
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel(label)
    }

    private func modifier(_ title: String, _ key: Key, spoken: String) -> some View {
        let isHeld = model.heldModifiers.contains(key)
        return Button { model.toggleModifier(key) } label: {
            cap(tint: isHeld ? .signal : nil) { Text(title).foregroundStyle(isHeld ? Color.onSignal : .primary) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(isHeld ? .isSelected : [])
    }

    private func cap<Content: View>(tint: Color? = nil, @ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.callout.weight(.medium))
            .frame(minWidth: 44, minHeight: 44)
            .padding(.horizontal, 6)
            .contentShape(.rect)
            .glassEffect((tint == nil ? Glass.overPicture : .regular.tint(tint)).interactive(), in: .rect(cornerRadius: 14))
    }
}
