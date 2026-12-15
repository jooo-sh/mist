import SwiftUI

@main
struct MistApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .onAppear { model.startActive() }
                .onChange(of: phase) { _, new in
                    model.notifications.handleScenePhase(new, hasRunningChat: model.hasRunningChat)
                    if new == .active {
                        model.handleForeground()
                    }
                }
        }
    }
}
