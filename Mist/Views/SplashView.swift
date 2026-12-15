import SwiftUI

/// Minimal launch splash matching UILaunchScreen (centered crystal mark on Theme.background).
struct SplashView: View {
    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            Image("LaunchLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 88, height: 88)
        }
    }
}
