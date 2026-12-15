import PhotosUI
import SwiftUI

/// A character's photo, or the crystal tinted in their color.
struct CharacterAvatar: View {
    @Environment(AppModel.self) private var model
    let character: Character
    var size: CGFloat = 56
    var active = false

    var body: some View {
        if let photo = model.characters.photos[character.id] {
            Image(uiImage: photo)
                .resizable()
                .scaledToFill()
                .frame(width: size * 0.82, height: size * 0.82)
                .clipShape(Circle())
                .overlay(Circle().stroke(character.color.opacity(active ? 0.9 : 0.35), lineWidth: max(1.5, size * 0.03)))
                .shadow(color: character.color.opacity(active ? 0.55 : 0), radius: size * 0.12)
                .frame(width: size, height: size)
                .animation(.easeInOut(duration: 0.6), value: active)
        } else {
            MistAvatar(size: size, active: active, color: character.color)
        }
    }
}

extension GatewayConnection.State {
    var label: String {
        switch self {
        case .connected: "Online"
        case .connecting: "Connecting…"
        case .idle: "Not connected"
        case .pairing: "Waiting for approval"
        case .failed: "Offline"
        }
    }

    var dotColor: Color {
        switch self {
        case .connected: .green
        case .connecting, .pairing: .yellow
        case .failed: .red
        case .idle: .gray
        }
    }
}

// MARK: - Editor

struct ContactEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var character: Character
    @State private var photoItem: PhotosPickerItem?
    @State private var newPhoto: UIImage?
    @State private var removePhoto = false
    @State private var agents: [(id: String, name: String)] = []
    @State private var confirmDelete = false

    private var isNew: Bool { model.characters.character(character.id) == nil }
    private var valid: Bool { !character.name.trimmingCharacters(in: .whitespaces).isEmpty }

    private var previewPhoto: UIImage? {
        if let newPhoto { return newPhoto }
        if removePhoto { return nil }
        return model.characters.photos[character.id]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        avatarPreview
                        HStack(spacing: 16) {
                            PhotosPicker(selection: $photoItem, matching: .images) {
                                Text(previewPhoto == nil ? "Add photo" : "Change photo")
                            }
                            if previewPhoto != nil {
                                Button("Remove", role: .destructive) { newPhoto = nil; removePhoto = true }
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.borderless)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }

                Section {
                    TextField("Name", text: $character.name)
                    TextField("About", text: $character.about, axis: .vertical).lineLimit(2...6)
                }

                Section("Color") {
                    ColorPaletteRow(selection: $character.colorHex)
                }

                Section {
                    Picker("Gateway", selection: $character.gatewayID) {
                        if model.store.profiles.isEmpty { Text("None").tag(UUID?.none) }
                        ForEach(model.store.profiles) { Text($0.name).tag(Optional($0.id)) }
                    }
                    if agents.isEmpty {
                        TextField("Agent ID (blank for default)", text: Binding(
                            get: { character.agentId ?? "" },
                            set: { character.agentId = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        Picker("Agent", selection: $character.agentId) {
                            Text("Default").tag(String?.none)
                            ForEach(agents, id: \.id) { a in
                                Text(a.name == a.id ? a.id : "\(a.name) (\(a.id))").tag(Optional(a.id))
                            }
                            if let id = character.agentId, !agents.contains(where: { $0.id == id }) {
                                Text(id).tag(Optional(id))
                            }
                        }
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    Text("Characters on the same gateway can talk to different OpenClaw agents. Manage gateways in Settings.")
                }

                if !isNew {
                    Section {
                        Button("Delete \(character.displayName)", role: .destructive) { confirmDelete = true }
                    } footer: {
                        Text("Chats stay on the gateway.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(isNew ? "New character" : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let wasNew = isNew
                        model.save(character, photo: newPhoto, removePhoto: removePhoto)
                        if wasNew { model.activate(character) }
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
            .confirmationDialog("Delete \(character.displayName)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    model.delete(character)
                    dismiss()
                }
            }
            .onChange(of: photoItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                        newPhoto = img
                        removePhoto = false
                    }
                }
            }
            .task(id: character.gatewayID) { agents = await model.agents(on: character.gatewayID) }
        }
    }

    @ViewBuilder private var avatarPreview: some View {
        if let img = previewPhoto {
            Image(uiImage: img).resizable().scaledToFill()
                .frame(width: 96, height: 96).clipShape(Circle())
                .overlay(Circle().stroke(character.color, lineWidth: 3))
        } else {
            MistAvatar(size: 112, color: character.color)
        }
    }
}
