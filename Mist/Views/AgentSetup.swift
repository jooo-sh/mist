import PhotosUI
import SwiftUI

/// Onboarding step two: connect to a gateway, pick which of its agents to talk to, and set
/// each one up as a character with a photo, name, bio and color.
struct AgentSetupView: View {
    @Environment(AppModel.self) private var model
    private var dismiss = SheetDismiss()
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
            .safeAreaInset(edge: .top, spacing: 0) {
                KitHeader(title: "Add agents", leading: .none) {
                    KitGlassButton(agents == nil ? "Later" : "Cancel") { dismiss() }
                }
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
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
                KitPillButton("Try again") { connection?.reconnectNow() }
            case .connected:
                if let loadError {
                    Text("Couldn't load agents").font(.title2.bold())
                    note(loadError)
                    KitPillButton("Try again") { Task { await load() } }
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
            // Agents behind a hidden character stay out of the list too.
            let list = try await model.agentDirectory(on: gatewayID).filter { a in
                !(model.character(for: a, on: gatewayID).map { model.characters.isHidden($0.id) } ?? false)
            }
            selected = Set(list.filter { model.character(for: $0, on: gatewayID) == nil }.map(\.id))
            agents = list
        } catch {
            loadError = error.localizedDescription
        }
    }

    // MARK: Picking

    private func picker(_ agents: [AgentInfo]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Who do you want to talk to?").font(.title2.bold()).foregroundStyle(Theme.text)
                    Text(agents.isEmpty ? "\(gatewayName) has no agents yet." : "Agents on \(gatewayName). Each one becomes a contact you can chat with.")
                        .font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
                .padding(.horizontal, 6)
                if !agents.isEmpty {
                    KitCard {
                        ForEach(agents) { a in
                            agentRow(a)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom) {
            KitPrimaryButton(selected.isEmpty ? "Done" : "Continue with \(selected.count)") { start(agents) }
                .frame(maxWidth: 480)
                .padding(.horizontal, 20).padding(.bottom, 8)
        }
    }

    private func agentRow(_ a: AgentInfo) -> some View {
        let existing = model.character(for: a, on: gatewayID)
        return Button { toggle(a.id) } label: {
            HStack(spacing: 14) {
                AgentAvatar(agent: a, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.name).font(.body.weight(.semibold)).foregroundStyle(Theme.text)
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
            .padding(.horizontal, 14).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(KitRowButtonStyle())
        .disabled(existing != nil)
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
        let ids = drafts.map(\.agent.id)
        Task {
            // Offer Mist's skill next for agents that don't have it yet.
            if let connection, connection.state == .connected {
                for id in ids {
                    if await AppSkill.status(on: connection, agentId: id) == .missing {
                        model.pendingMistSetup = gatewayID
                        break
                    }
                }
            }
            dismiss()
        }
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
        KitPage(title: count > 1 ? "\(index + 1) of \(count)" : "Set up \(draft.agent.name)", leading: .back) {
            KitGlassButton(index + 1 < count ? "Next" : "Done", prominent: true, action: next).disabled(!valid)
        } content: {
            PhotoEditor(photo: $draft.photo, color: draft.character.color, original: draft.agent.avatar)
                .frame(maxWidth: .infinity)
            KitSection(footer: "Talks to the `\(draft.agent.id)` agent on \(gatewayName).") {
                KitTextField("Name", text: $draft.character.name)
                KitTextField("About", text: $draft.character.about, axis: .vertical)
            }
            KitSection("Color") {
                ColorPaletteRow(selection: $draft.character.colorHex).padding(.horizontal, 12)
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
            HStack(spacing: 10) {
                PhotosPicker(selection: $item, matching: .images) {
                    KitPillLabel(photo == nil ? "Add photo" : "Change photo")
                }
                .buttonStyle(.plain)
                if let original, photo !== original {
                    KitPillButton("Use gateway photo") { photo = original }
                }
                if photo != nil {
                    KitPillButton("Remove", role: .destructive) { photo = nil }
                }
            }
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
