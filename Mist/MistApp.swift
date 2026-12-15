import SwiftUI
import UIKit

@main
struct MistApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                #if targetEnvironment(macCatalyst)
                // As narrow as Telegram's compact window; below 720pt wide it uses the phone layout.
                .frame(minWidth: 360, minHeight: 480)
                .background(WindowMinSize(CGSize(width: 360, height: 480)))
                #endif
                .onAppear { model.startActive() }
                .onOpenURL { url in
                    // mist://open?character=<uuid>&session=<key>
                    guard url.scheme == "mist", url.host() == "open",
                          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                          let id = items.first(where: { $0.name == "character" })?.value.flatMap(UUID.init(uuidString:))
                    else { return }
                    let session = items.first(where: { $0.name == "session" })?.value
                    model.notifications.openConversation(characterID: id, sessionKey: session)
                }
                .onChange(of: phase) { _, new in
                    model.notifications.handleScenePhase(new, hasRunningChat: model.hasRunningChat)
                    if new == .active {
                        model.handleForeground()
                    }
                }
        }
        #if targetEnvironment(macCatalyst)
        .defaultSize(width: 1100, height: 760)
        .windowResizability(.contentMinSize)
        #endif
    }
}

#if targetEnvironment(macCatalyst)
/// Sets the window scene's minimum size once the view is in a window; Catalyst's default
/// minimum is much wider than a phone-sized window.
private struct WindowMinSize: UIViewRepresentable {
    let size: CGSize
    init(_ size: CGSize) { self.size = size }

    final class Probe: UIView {
        var size: CGSize = .zero
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene else { return }
            scene.sizeRestrictions?.minimumSize = size
        }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.size = size
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ v: Probe, context: Context) {
        v.size = size
        v.window?.windowScene?.sizeRestrictions?.minimumSize = size
    }
}
#endif
