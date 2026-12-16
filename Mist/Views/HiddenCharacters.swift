import LocalAuthentication
import SwiftUI

enum DeviceAuth {
    /// Face ID, Touch ID or Optic ID, falling back to the device passcode (or the Mac's password).
    /// Without any of those set up, it lets you through: there's nothing to check against.
    static func unlock(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return (error as? LAError)?.code == .passcodeNotSet
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    static var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "your passcode"
        }
    }
}

/// The row in Settings that unlocks hidden characters. It doesn't say how many there are, so
/// it looks the same whether or not anything is hidden. Leaving Settings locks it again.
struct HiddenCharactersSection: View {
    @Environment(AppModel.self) private var model
    @State private var unlocked = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        KitSection("Hidden", footer: unlocked
                   ? "Unhide a character to bring them back to your chats, notifications and Siri suggestions."
                   : "Long-press a character in your chats to hide them. They come back here, with \(DeviceAuth.biometryName).") {
            if unlocked {
                let hidden = model.characters.hidden
                if hidden.isEmpty {
                    KitRow("No hidden characters", icon: "eye.slash", iconColor: Theme.secondaryText)
                }
                ForEach(hidden) { c in
                    HStack(spacing: 12) {
                        CharacterAvatar(character: c, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.displayName).foregroundStyle(Theme.text)
                            Text(model.profile(for: c)?.name ?? "No gateway")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                        KitPillButton("Unhide") {
                            Haptics.impact(.light)
                            withAnimation(.snappy) { model.unhide(c) }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                }
                KitRow("Lock", icon: "lock") { withAnimation(.snappy) { unlocked = false } }
            } else {
                KitRow("Hidden characters", icon: "eye.slash", chevron: true) {
                    Task {
                        if await DeviceAuth.unlock(reason: "Show hidden characters") {
                            withAnimation(.snappy) { unlocked = true }
                        }
                    }
                }
            }
        }
        .onChange(of: phase) { _, new in
            if new != .active { unlocked = false }
        }
        .onDisappear { unlocked = false }
    }
}
