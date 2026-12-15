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
        Section {
            switch notifications.authorizationStatus {
            case .denied:
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    Label("Allow in iOS Settings", systemImage: "bell.slash")
                }
            case .notDetermined:
                Button {
                    Task {
                        let granted = await notifications.requestAuthorization()
                        if granted { notifications.isEnabled = true }
                    }
                } label: {
                    Label("Enable notifications", systemImage: "bell.badge")
                }
            default:
                Toggle("Notifications", isOn: $notifications.isEnabled)
                if notifications.isEnabled {
                    Button {
                        guard !sendingTest else { return }
                        sendingTest = true
                        Task {
                            _ = await notifications.sendTestNotification(delay: 0.25)
                            try? await Task.sleep(for: .milliseconds(600))
                            sendingTest = false
                        }
                    } label: {
                        Label("Send test notification", systemImage: "paperplane")
                    }
                    .disabled(sendingTest)
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Show native banners with your character's profile picture when they reply.")
        }
        .task { await notifications.refreshAuthorizationStatus() }
    }
}
