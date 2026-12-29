import SwiftUI

extension Color {
    /// The one accent: pale lime at night, deep teal by day.
    static let signal = Color(light: Color(red: 0.03, green: 0.40, blue: 0.40), dark: Color(red: 0.78, green: 0.94, blue: 0.47))
    /// Text on top of `signal`.
    static let onSignal = Color(light: .white, dark: Color(red: 0.05, green: 0.14, blue: 0.16))
    static let skyTop = Color(light: Color(red: 0.86, green: 0.93, blue: 0.92), dark: Color(red: 0.03, green: 0.10, blue: 0.13))
    static let skyBottom = Color(light: Color(red: 0.70, green: 0.84, blue: 0.83), dark: Color(red: 0.06, green: 0.25, blue: 0.29))

    private init(light: Color, dark: Color) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
    }
}

extension Glass {
    /// Dark enough that white text stays readable over a white window on the PC.
    static var overPicture: Glass { .regular.tint(.black.opacity(0.45)) }
}

/// A graduated sky: wide arcs marked off like the scale on a sextant.
struct SkyBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            LinearGradient(colors: [.skyTop, .skyBottom], startPoint: .top, endPoint: .bottom)
            Canvas { context, size in
                let center = CGPoint(x: size.width * 0.08, y: size.height * 0.96)
                let reach = hypot(size.width, size.height)
                for ring in 1...7 {
                    let radius = reach * CGFloat(ring) / 7
                    var arc = Path()
                    arc.addArc(center: center, radius: radius, startAngle: .degrees(-100), endAngle: .degrees(10), clockwise: false)
                    let strength = colorScheme == .dark ? 0.20 : 0.34
                    context.stroke(arc, with: .color(.signal.opacity(strength * (1 - Double(ring) / 9))), lineWidth: 1)

                    guard ring.isMultiple(of: 2) else { continue }
                    var ticks = Path()
                    for degree in stride(from: -100.0, through: 10, by: 2) {
                        let angle = degree * .pi / 180
                        let length: CGFloat = degree.truncatingRemainder(dividingBy: 10) == 0 ? 12 : 6
                        ticks.move(to: CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
                        ticks.addLine(to: CGPoint(x: center.x + cos(angle) * (radius - length), y: center.y + sin(angle) * (radius - length)))
                    }
                    context.stroke(ticks, with: .color(.signal.opacity(strength * 0.8)), lineWidth: 1)
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension View {
    /// The main action on a screen.
    func primaryAction() -> some View {
        buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .foregroundStyle(Color.onSignal)
    }
}
