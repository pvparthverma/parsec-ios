import SwiftUI

@main
struct ArcsecondApp: App {
    @State private var app = AppModel()
    @State private var preferences = Preferences()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(preferences)
                .tint(.signal)
        }
    }
}
