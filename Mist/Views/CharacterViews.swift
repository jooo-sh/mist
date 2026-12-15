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
    private var dismiss = SheetDismiss()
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
        KitPage(title: isNew ? "New character" : "Edit", leading: .cancel) {
            KitGlassButton("Save", prominent: true) {
                let wasNew = isNew
                model.save(character, photo: newPhoto, removePhoto: removePhoto)
                if wasNew { model.activate(character) }
                dismiss()
            }
            .disabled(!valid)
        } content: {
            VStack(spacing: 14) {
                avatarPreview
                HStack(spacing: 10) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        KitPillLabel(previewPhoto == nil ? "Add photo" : "Change photo")
                    }
                    .buttonStyle(.plain)
                    if previewPhoto != nil {
                        KitPillButton("Remove", role: .destructive) { newPhoto = nil; removePhoto = true }
                    }
                }
            }
            .frame(maxWidth: .infinity)

            KitCard {
                KitTextField("Name", text: $character.name)
                KitTextField("About", text: $character.about, axis: .vertical)
            }

            KitSection("Color") {
                ColorPaletteRow(selection: $character.colorHex).padding(.horizontal, 12)
            }

            KitSection("Connection", footer: "Characters on the same gateway can talk to different OpenClaw agents. Manage gateways in Settings.") {
                KitChoiceRow(title: "Gateway", icon: "server.rack",
                             options: model.store.profiles.isEmpty ? [UUID?.none] : model.store.profiles.map { Optional($0.id) },
                             selection: $character.gatewayID) { id in
                    model.store.profiles.first { $0.id == id }?.name ?? "None"
                }
                if agents.isEmpty {
                    KitTextField("Agent ID (blank for default)", text: Binding(
                        get: { character.agentId ?? "" },
                        set: { character.agentId = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }),
                        monospaced: true)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    KitChoiceRow(title: "Agent", icon: "cpu", options: agentOptions, selection: $character.agentId) { id in
                        guard let id else { return "Default" }
                        guard let a = agents.first(where: { $0.id == id }) else { return id }
                        return a.name == a.id ? a.id : "\(a.name) (\(a.id))"
                    }
                }
            }

            if !isNew {
                KitSection(footer: "Chats stay on the gateway.") {
                    KitRow("Delete \(character.displayName)", icon: "trash", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .confirm("Delete \(character.displayName)?", isPresented: $confirmDelete, action: "Delete") {
            model.delete(character)
            dismiss()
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

    private var agentOptions: [String?] {
        var ids: [String?] = [nil] + agents.map { Optional($0.id) }
        if let id = character.agentId, !agents.contains(where: { $0.id == id }) { ids.append(id) }
        return ids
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
