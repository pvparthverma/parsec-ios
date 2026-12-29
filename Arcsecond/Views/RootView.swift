import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if app.isSignedIn {
                ComputersView().transition(.opacity)
            } else {
                SignInView().transition(.opacity)
            }
        }
        .animation(.smooth, value: app.isSignedIn)
    }
}
