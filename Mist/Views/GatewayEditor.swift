import SwiftUI

struct GatewayEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var profile: GatewayProfile
    @State private var token = ""
    @State private var confirmDelete = false

    private var isNew: Bool { !model.store.profiles.contains { $0.id == profile.id } }
    private var valid: Bool {
        !profile.name.trimmingCharacters(in: .whitespaces).isEmpty && profile.websocketURL != nil && !profile.url.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name, e.g. Home server", text: $profile.name)
                    TextField("wss://host.tailnet.ts.net", text: $profile.url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Use the gateway's Tailscale Serve URL, or a tailnet IP and port such as 100.64.0.1:18789. Keep the Tailscale app connected.")
                }

                Section {
                    SecureField(isNew || profile.token == nil ? "Gateway token" : "Unchanged", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Authentication")
                } footer: {
                    Text("Get it on the host with `openclaw config get gateway.auth.token`. It's stored in the iOS Keychain. Next, you'll pick which agents to chat with.")
                }

                if !isNew {
                    Section {
                        Button("Add agents from this gateway", systemImage: "person.2.badge.plus") {
                            model.pendingAgentSetup = profile.id
                            dismiss()
                        }
                        Button("Connectors", systemImage: "puzzlepiece.extension") {
                            let id = profile.id
                            dismiss()
                            Task { try? await Task.sleep(for: .milliseconds(350)); model.openConnectors(gatewayID: id) }
                        }
                    }
                    Section {
                        Button("Remove gateway", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "Add gateway" : profile.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Connect" : "Save") {
                        let wasNew = isNew
                        model.save(profile, token: token.isEmpty ? nil : token)
                        // Next step: pick this gateway's agents, once this sheet is gone.
                        if wasNew { model.pendingAgentSetup = profile.id }
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
            .confirmationDialog("Remove \(profile.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    model.delete(profile)
                    dismiss()
                }
            }
        }
        .presentationDetents([.large])
    }
}
