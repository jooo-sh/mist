import SwiftUI
import UIKit
import UserNotifications

/// Reusable Settings section for enabling, managing, and previewing native notifications.
struct NotificationSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var sendingTest = false
    @State private var barkKeyInput = ""
    @State private var barkMessage: String?
    @State private var sendingBarkTest = false
    @State private var copiedKey = false

    private var notifications: NotificationManager { model.notifications }

    var body: some View {
        @Bindable var notifications = notifications
        KitSection("Notifications", footer: footer) {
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
                    KitRow("Preview in-app banner", icon: "rectangle.topthird.inset.filled") {
                        notifications.sendTestBanner()
                    }
                    KitSegmentedRow(title: "When Mist is closed", icon: "moon.zzz",
                                    options: NotificationManager.BackgroundDelivery.allCases,
                                    selection: $notifications.backgroundDelivery) { $0.title }
                    switch notifications.backgroundDelivery {
                    case .stayConnected: stayConnectedRows
                    case .bark: barkRows
                    }
                }
            }
        }
        .task { await notifications.refreshAuthorizationStatus() }
    }

    private var footer: String {
        guard notifications.isEnabled, notifications.isAuthorized else {
            return "Replies show as a banner inside Mist while it's open, and as a notification when it isn't."
        }
        switch notifications.backgroundDelivery {
        case .stayConnected:
            return "Replies show as a banner inside Mist while it's open. Stay connected keeps Mist running in the background so notifications arrive instantly; it uses some battery, and only covers the gateway you have open."
        case .bark:
            return """
                Replies show as a banner inside Mist while it's open. When it's closed, your gateway sends them through the free Bark app, encrypted so Bark's server can't read them. No battery cost, and it works even after swiping Mist away.

                Setup: install Bark and paste the URL from its home screen above. In Bark, open Push Encryption, choose AES256 and CBC, paste the encryption key, type any 16 characters as the IV, and tap Done.
                """
        }
    }

    @ViewBuilder private var stayConnectedRows: some View {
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

    // MARK: - Bark

    private var bark: BarkPush { notifications.bark }

    private var barkStatus: String {
        if let barkMessage { return barkMessage }
        switch bark.status {
        case .off: return bark.key.isEmpty ? "Paste your Bark URL below" : "Off"
        case .connecting: return "Connecting…"
        case .ready(let n): return n == 1 ? "Ready on 1 gateway" : "Ready on \(n) gateways"
        case .failed(let error): return error
        }
    }

    @ViewBuilder private var barkRows: some View {
        KitRow("Bark", icon: "bell.and.waves.left.and.right", subtitle: barkStatus)
        ForEach(bark.missingPlugin, id: \.self) { id in
            let name = model.store.profiles.first { $0.id == id }?.name ?? "gateway"
            KitRow("Install Mist push on \(name)", icon: "arrow.down.circle", subtitle: "Needed for Bark", chevron: true) {
                model.pendingMistSetup = id
                model.showingSettings = false
            }
        }
        HStack(spacing: 0) {
            KitTextField(bark.key.isEmpty ? "https://api.day.app/your-key" : "Key saved · paste to change",
                         text: $barkKeyInput, monospaced: true)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(saveBarkKey)
            if !barkKeyInput.isEmpty {
                KitPillButton("Save", action: saveBarkKey).padding(.trailing, 10)
            }
        }
        KitRow("Encryption key", icon: "lock", subtitle: bark.encryptionKey) {
            UIPasteboard.general.string = bark.encryptionKey
            copiedKey = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copiedKey = false
            }
        } trailing: {
            Image(systemName: copiedKey ? "checkmark" : "doc.on.doc")
        }
        KitRow("Send Bark test", icon: "paperplane", subtitle: "Arrives as a Bark notification") {
            guard !sendingBarkTest else { return }
            sendingBarkTest = true
            barkMessage = nil
            Task {
                let error = await bark.sendTest()
                barkMessage = error.map { "Test failed: \($0)" } ?? "Test sent"
                sendingBarkTest = false
            }
        }
        .disabled(sendingBarkTest || bark.key.isEmpty)
    }

    private func saveBarkKey() {
        guard !barkKeyInput.isEmpty else { return }
        if bark.setKey(barkKeyInput) {
            barkKeyInput = ""
            barkMessage = nil
        } else {
            barkMessage = "That doesn't look like a Bark key or URL"
        }
    }
}
