import SwiftUI
import UIKit
import UserNotifications

/// Reusable Settings section for enabling, managing, and previewing native notifications.
struct NotificationSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var sendingTest = false

    private var notifications: NotificationManager { model.notifications }

    var body: some View {
        @Bindable var notifications = notifications
        KitSection("Notifications", footer: "Replies show as a banner inside Mist while it's open, and as an iOS notification with your character's picture when it isn't. Staying connected keeps Mist running in the background so those arrive instantly; it uses a little more battery.") {
            switch notifications.authorizationStatus {
            case .denied:
                KitRow("Allow in Settings", icon: "bell.slash", chevron: true) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
            case .notDetermined:
                KitRow("Enable notifications", icon: "bell.badge") {
                    Task {
                        let granted = await notifications.requestAuthorization()
                        if granted { notifications.isEnabled = true }
                    }
                }
            default:
                KitToggleRow("Notifications", icon: "bell", isOn: $notifications.isEnabled)
                if notifications.isEnabled {
                    KitToggleRow("Stay connected in background", icon: "bolt.horizontal",
                                 isOn: $notifications.stayConnected)
                    KitRow("Preview in-app banner", icon: "rectangle.topthird.inset.filled") {
                        notifications.sendTestBanner()
                    }
                    KitRow("Test notification", icon: "paperplane",
                           subtitle: sendingTest ? "Leave Mist or lock your phone…" : "Arrives in 5 seconds") {
                        guard !sendingTest else { return }
                        sendingTest = true
                        Task {
                            _ = await notifications.sendTestNotification(delay: 5)
                            try? await Task.sleep(for: .seconds(5))
                            sendingTest = false
                        }
                    }
                    .disabled(sendingTest)
                }
            }
        }
        .task { await notifications.refreshAuthorizationStatus() }
    }
}
