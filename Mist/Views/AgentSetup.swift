import PhotosUI
import SwiftUI

/// Onboarding step two: connect to a gateway, pick which of its agents to talk to, and set
/// each one up as a character with a photo, name, bio and color.
struct AgentSetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let gatewayID: UUID

    @State private var connection: GatewayConnection?
    @State private var agents: [AgentInfo]?
    @State private var loadError: String?
    @State private var selected: Set<String> = []
    @State private var drafts: [AgentDraft] = []
    @State private var path: [Int] = []

    private var gatewayName: String { model.store.profiles.first { $0.id == gatewayID }?.name ?? "your gateway" }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let agents {
                    picker(agents)
                } else {
                    status
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
            .navigationTitle("Add agents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(agents == nil ? "Later" : "Cancel") { dismiss() } }
            }
            .navigationDestination(for: Int.self) { i in
                AgentDraftPage(draft: $drafts[i], index: i, count: drafts.count, gatewayName: gatewayName) {
                    if i + 1 < drafts.count { path.append(i + 1) } else { finish() }
                }
            }
        }
        .onAppear { connection = model.startConnection(to: gatewayID) }
        .task(id: connection?.state == .connected) { await load() }
        .interactiveDismissDisabled(!drafts.isEmpty)
    }

    // MARK: Connecting

    @ViewBuilder private var status: some View {
        VStack(spacing: 18) {
            Spacer()
            MistAvatar(size: 96, active: connection?.state == .connected)
            switch connection?.state ?? .idle {
            case .pairing(let requestId):
                Text("Approve this device").font(.title2.bold())
                note("Run this on the gateway host. Mist connects as soon as it's approved.")
                command(requestId.map { "openclaw devices approve \($0)" } ?? "openclaw devices list")
                ProgressView().padding(.top, 4)
            case .failed(let message):
                Text("Couldn't connect").font(.title2.bold())
                note(message)
                Button("Try again") { connection?.reconnectNow() }.buttonStyle(.glass)
            case .connected:
                if let loadError {
                    Text("Couldn't load agents").font(.title2.bold())
                    note(loadError)
                    Button("Try again") { Task { await load() } }.buttonStyle(.glass)
                } else {
                    ProgressView()
                    note("Finding agents on \(gatewayName)…")
                }
            case .connecting, .idle:
                ProgressView()
                note("Connecting to \(gatewayName)…")
            }
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 32)
    }

    private func note(_ text: String) -> some View {
        Text(text).multilineTextAlignment(.center).foregroundStyle(Theme.secondaryText)
    }

    private func command(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            Spacer(minLength: 8)
            CopyButton(text: text)
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }

    private func load() async {
        guard connection?.state == .connected, agents == nil else { return }
        loadError = nil
        do {
            let list = try await model.agentDirectory(on: gatewayID)
            selected = Set(list.filter { model.character(for: $0, on: gatewayID) == nil }.map(\.id))
            agents = list
        } catch {
            loadError = error.localizedDescription
        }
    }

    // MARK: Picking

    private func picker(_ agents: [AgentInfo]) -> some View {
        List {
            Section {
                ForEach(agents) { a in
                    let existing = model.character(for: a, on: gatewayID)
                    Button { toggle(a.id) } label: {
                        HStack(spacing: 14) {
                            AgentAvatar(agent: a, size: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.name).font(.body.weight(.semibold)).foregroundStyle(.white)
                                Text(a.isDefault ? "\(a.id) · default" : a.id)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(Theme.secondaryText)
                            }
                            Spacer()
                            if let existing {
                                Text("Added as \(existing.displayName)").font(.caption).foregroundStyle(Theme.secondaryText)
                            } else {
                                Image(systemName: selected.contains(a.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title2)
                                    .foregroundStyle(selected.contains(a.id) ? Theme.mist : Theme.secondaryText)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(existing != nil)
                }
            } header: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Who do you want to talk to?").font(.title2.bold()).foregroundStyle(.white)
                    Text(agents.isEmpty ? "\(gatewayName) has no agents yet." : "Agents on \(gatewayName). Each one becomes a contact you can chat with.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                .textCase(nil)
                .padding(.bottom, 8)
            }
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            Button { start(agents) } label: {
                Text(selected.isEmpty ? "Done" : "Continue with \(selected.count)")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .padding(.horizontal, 20).padding(.bottom, 8)
        }
    }

    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func start(_ agents: [AgentInfo]) {
        guard !selected.isEmpty else { dismiss(); return }
        var used = Set(model.characters.characters.map(\.colorHex))
        drafts = agents.filter { selected.contains($0.id) }.map { a in
            let color = Character.palette.first { !used.contains($0) } ?? Character.palette.randomElement()!
            used.insert(color)
            return AgentDraft(agent: a, character: Character(name: a.name, gatewayID: gatewayID, agentId: a.id, colorHex: color),
                              photo: a.avatar)
        }
        path = [0]
    }

    private func finish() {
        model.addCharacters(drafts.map { ($0.character, $0.photo) })
        dismiss()
    }
}

struct AgentDraft: Identifiable {
    let agent: AgentInfo
    var character: Character
    var photo: UIImage?
    var id: String { agent.id }
}

// MARK: - One agent

private struct AgentDraftPage: View {
    @Binding var draft: AgentDraft
    let index: Int
    let count: Int
    let gatewayName: String
    let next: () -> Void

    private var valid: Bool { !draft.character.name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        Form {
            Section {
                PhotoEditor(photo: $draft.photo, color: draft.character.color, original: draft.agent.avatar)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
            Section {
                TextField("Name", text: $draft.character.name)
                TextField("About", text: $draft.character.about, axis: .vertical).lineLimit(2...6)
            } footer: {
                Text("Talks to the `\(draft.agent.id)` agent on \(gatewayName).")
            }
            Section("Color") {
                ColorPaletteRow(selection: $draft.character.colorHex)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle(count > 1 ? "\(index + 1) of \(count)" : "Set up \(draft.agent.name)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(index + 1 < count ? "Next" : "Done", action: next).disabled(!valid)
            }
        }
    }
}

// MARK: - Shared pieces

/// An agent's gateway picture, its emoji, or the crystal.
struct AgentAvatar: View {
    let agent: AgentInfo
    var size: CGFloat = 48

    var body: some View {
        if let img = agent.avatar {
            Image(uiImage: img).resizable().scaledToFill()
                .frame(width: size, height: size).clipShape(Circle())
        } else if let emoji = agent.emoji {
            Text(emoji).font(.system(size: size * 0.55))
                .frame(width: size, height: size)
                .glassEffect(.regular, in: .circle)
        } else {
            MistAvatar(size: size)
        }
    }
}

/// Big avatar with photo picker, used by the contact editor and agent setup.
struct PhotoEditor: View {
    @Binding var photo: UIImage?
    let color: Color
    /// The gateway's picture, offered again after the photo is changed or removed.
    var original: UIImage?
    @State private var item: PhotosPickerItem?

    var body: some View {
        VStack(spacing: 12) {
            if let photo {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: 96, height: 96).clipShape(Circle())
                    .overlay(Circle().stroke(color, lineWidth: 3))
            } else {
                MistAvatar(size: 112, color: color)
            }
            HStack(spacing: 16) {
                PhotosPicker(selection: $item, matching: .images) {
                    Text(photo == nil ? "Add photo" : "Change photo")
                }
                if let original, photo !== original {
                    Button("Use gateway photo") { photo = original }
                }
                if photo != nil {
                    Button("Remove", role: .destructive) { photo = nil }
                }
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.borderless)
        }
        .onChange(of: item) { _, item in
            Task {
                if let data = try? await item?.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                    photo = img
                }
            }
        }
    }
}

struct ColorPaletteRow: View {
    @Binding var selection: UInt32

    var body: some View {
        HStack {
            ForEach(Character.palette, id: \.self) { hex in
                Button { selection = hex } label: {
                    Circle().fill(Color(hex: hex))
                        .frame(width: 28, height: 28)
                        .overlay(Circle().stroke(.white, lineWidth: selection == hex ? 2.5 : 0).padding(-4))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
    }
}
