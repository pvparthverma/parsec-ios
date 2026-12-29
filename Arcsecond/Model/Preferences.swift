import Foundation
import Observation
import StreamKit

@MainActor @Observable
final class Preferences {
    enum Corner: String, Codable, CaseIterable {
        case topLeading, topTrailing, bottomLeading, bottomTrailing
    }

    private struct Values: Codable, Equatable {
        var touchMode = TouchMode.trackpad
        var sensitivity = 1.0
        var naturalScrolling = true
        var quality = StreamQuality()
        var showsStats = false
        var isMuted = false
        var showsPreviews = true
        var controlsCorner = Corner.topTrailing
    }

    private static let key = "preferences"
    private let defaults: UserDefaults
    private var values: Values {
        didSet {
            guard values != oldValue, let data = try? JSONEncoder().encode(values) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        values = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Values.self, from: $0) } ?? Values()
    }

    var touchMode: TouchMode { get { values.touchMode } set { values.touchMode = newValue } }
    var sensitivity: Double { get { values.sensitivity } set { values.sensitivity = newValue } }
    var naturalScrolling: Bool { get { values.naturalScrolling } set { values.naturalScrolling = newValue } }
    var quality: StreamQuality { get { values.quality } set { values.quality = newValue } }
    var showsStats: Bool { get { values.showsStats } set { values.showsStats = newValue } }
    var isMuted: Bool { get { values.isMuted } set { values.isMuted = newValue } }
    var showsPreviews: Bool { get { values.showsPreviews } set { values.showsPreviews = newValue } }
    var controlsCorner: Corner { get { values.controlsCorner } set { values.controlsCorner = newValue } }
}
