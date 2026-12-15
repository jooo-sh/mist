import SwiftUI

struct GatewayEditor: View {
    @Environment(AppModel.self) private var model
    private var dismiss = SheetDismiss()
    @State var profile: GatewayProfile
    @State private var token = ""
    @State private var confirmDelete = false

    private var isNew: Bool { !model.store.profiles.contains { $0.id == profile.id } }
    private var valid: Bool {
        !profile.name.trimmingCharacters(in: .whitespaces).isEmpty && profile.websocketURL != nil && !profile.url.isEmpty
    }

    var body: some View {
        KitPage(title: isNew ? "Add gateway" : profile.name, leading: .cancel) {
            KitGlassButton(isNew ? "Connect" : "Save", prominent: true) {
                let wasNew = isNew
                model.save(profile, token: token.isEmpty ? nil : token)
                // Next step: pick this gateway's agents, once this sheet is gone.
                if wasNew { model.pendingAgentSetup = profile.id }
                dismiss()
            }
            .disabled(!valid)
        } content: {
            KitSection("Gateway", footer: "The address your phone reaches the gateway at, such as `wss://gateway.example.com`, a Tailscale Serve URL, or an IP and port like `192.168.1.20:18789`.") {
                KitTextField("Name, e.g. Home server", text: $profile.name)
                KitTextField("wss://gateway.example.com", text: $profile.url)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            KitSection("Authentication", footer: "Get it on the host with `openclaw config get gateway.auth.token`. It's stored in the Keychain. Next, you'll pick which agents to chat with.") {
                KitTextField(isNew || profile.token == nil ? "Gateway token" : "Unchanged", text: $token, secure: true)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            if !isNew {
                KitCard {
                    KitRow("Add agents from this gateway", icon: "person.2.badge.plus", chevron: true) {
                        model.pendingAgentSetup = profile.id
                        dismiss()
                    }
                    KitRow("Mist features", icon: "sparkles", subtitle: "Rich replies and notifications", chevron: true) {
                        model.pendingMistSetup = profile.id
                        dismiss()
                    }
                    KitRow("Connectors", icon: "puzzlepiece.extension", chevron: true) {
                        let id = profile.id
                        dismiss()
                        Task { try? await Task.sleep(for: .milliseconds(350)); model.openConnectors(gatewayID: id) }
                    }
                }
                KitCard {
                    KitRow("Remove gateway", icon: "trash", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .confirm("Remove \(profile.name)?", isPresented: $confirmDelete, action: "Remove") {
            model.delete(profile)
            dismiss()
        }
    }
}
