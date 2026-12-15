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

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.store.profiles) { p in
                        Button {
                            open { model.editing = p }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(p.name).foregroundStyle(.white)
                                Text(p.url).font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                        }
                    }
                    Button("Add a gateway", systemImage: "plus") {
                        open { model.editing = GatewayProfile(name: "", url: "") }
                    }
                } header: {
                    Text("Gateways")
                } footer: {
                    Text("Each character connects through one of these.")
                }
                if !model.store.profiles.isEmpty {
                    Section {
                        Button {
                            model.pendingConnectors = model.activeCharacter?.gatewayID.map { ConnectorsTarget(gatewayID: $0, agentId: model.activeCharacter?.agentId) }
                                ?? ConnectorsTarget(gatewayID: model.store.profiles[0].id)
                            dismiss()
                        } label: {
                            Label("Connectors", systemImage: "puzzlepiece.extension")
                        }
                    } footer: {
                        Text("Add tools, services and skills to your gateway.")
                    }
                }
                NotificationSettingsSection()
                AppIconSettingsSection()
                Section("This device") {
                    LabeledContent("Device ID") {
                        Text(String(model.identity.deviceId.prefix(16)) + "…")
                            .font(.system(.footnote, design: .monospaced))
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    /// Opens another sheet after this one finishes dismissing.
    private func open(_ present: @escaping () -> Void) {
        dismiss()
        Task { try? await Task.sleep(for: .milliseconds(350)); present() }
    }
}
