import SwiftUI

struct MistSetupTarget: Identifiable {
    let gatewayID: UUID
    var id: UUID { gatewayID }
}

/// Sets a gateway up for Mist from the phone: the `mist-app` skill on each agent (so replies can
/// use bubbles, reactions, voice notes and components), and optionally the `mist-push` plugin
/// for Bark notifications. Both need admin access, which this asks for when missing.
struct MistSetupView: View {
    @Environment(AppModel.self) private var model
    private var dismiss = SheetDismiss()
    let gatewayID: UUID

    @State private var connection: GatewayConnection?
    @State private var skill: [String: AppSkill.Status] = [:]
    @State private var push: MistPushPlugin.Status = .unknown
    @State private var working: Work?
    @State private var error: String?
    @State private var showAdmin = false
    @State private var review: ConnectorStore.InstallReview?
    /// Agents the skill is being installed on right now.
    @State private var installing: Set<String> = []

    enum Work { case skill, push }

    init(gatewayID: UUID) { self.gatewayID = gatewayID }

    private var gatewayName: String { model.store.profiles.first { $0.id == gatewayID }?.name ?? "your gateway" }

    /// Each agent with the characters that talk to it.
    private var agents: [(id: String, names: String)] {
        let chars = model.characters.characters.filter { $0.gatewayID == gatewayID }
        var order: [String] = []
        var names: [String: [String]] = [:]
        for c in chars {
            let id = model.agentID(for: c)
            if names[id] == nil { order.append(id) }
            names[id, default: []].append(c.displayName)
        }
        return order.map { ($0, names[$0]!.joined(separator: ", ")) }
    }

    private var needsSkill: [String] { agents.map(\.id).filter { !(skill[$0] == .installed) } }

    var body: some View {
        KitPage(title: "Mist features", leading: .close) {
            if connection?.state != .connected {
                KitSection {
                    KitRow("Connecting to \(gatewayName)…", icon: "antenna.radiowaves.left.and.right") { ProgressView() }
                }
            } else {
                skillSection
                pushSection
            }
            if let error {
                Text(error).font(.footnote).foregroundStyle(Theme.danger).padding(.horizontal, 6)
            }
        }
        .onAppear { connection = model.startConnection(to: gatewayID) }
        .task(id: connection?.state == .connected) { await refresh() }
        .appSheet(isPresented: $showAdmin) {
            if let connection {
                AdminAccessSheet(connection: connection, gatewayName: gatewayName,
                                 reason: "Installing Mist's skill and plugin changes \(gatewayName), so Mist needs admin access. You approve it once on the gateway host.")
            }
        }
        .confirm(review?.title ?? "", isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } }),
                 message: review?.message, action: "Install") {
            guard let r = review else { return }
            review = nil
            Task { await run(.push) { try await r.retry(); try await finishPush() } }
        }
    }

    // MARK: Skill

    @ViewBuilder private var skillSection: some View {
        KitSection("Rich replies", footer: "Installs Mist's skill on these agents so they know how Mist shows replies: chat bubbles, reactions, voice notes, and cards like charts, polls and maps. Replies elsewhere stay plain.") {
            if agents.isEmpty {
                KitRow("No characters on \(gatewayName) yet", icon: "person.crop.circle.badge.questionmark")
            }
            ForEach(agents, id: \.id) { a in
                KitRow(a.names, icon: "cpu", subtitle: a.id,
                       value: installing.contains(a.id) ? "Installing…" : label(skill[a.id] ?? .unknown))
            }
            if !needsSkill.isEmpty {
                let updating = needsSkill.allSatisfy { skill[$0] == .outdated }
                KitRow(updating ? "Update skill" : "Install skill", icon: "sparkles",
                       subtitle: needsSkill.count == agents.count ? nil : "On \(needsSkill.joined(separator: ", "))",
                       action: { if working == nil { install() } }) {
                    if working == .skill { ProgressView() }
                }
            }
        }
    }

    private func label(_ s: AppSkill.Status) -> String {
        switch s {
        case .installed: "Installed"
        case .outdated: "Older version"
        case .missing: "Not installed"
        case .unknown: "Checking…"
        }
    }

    private func install() {
        guard let connection else { return }
        let ids = needsSkill
        Task {
            await run(.skill) {
                installing = Set(ids)
                defer { installing = [] }
                try await AppSkill.install(on: connection, agentIds: ids)
                await model.refreshAppSkill(on: gatewayID)
            }
        }
    }

    // MARK: Push

    @ViewBuilder private var pushSection: some View {
        KitSection("Notifications while Mist is closed", footer: "Optional. The mist-push plugin lets \(gatewayName) send replies through the free Bark app when Mist isn't running. Choose Bark in Settings → Notifications to use it.") {
            switch push {
            case .ready:
                KitRow("Mist push", icon: "bell.and.waves.left.and.right", value: "Installed")
            case .unknown:
                KitRow("Mist push", icon: "bell.and.waves.left.and.right", value: "Checking…")
            case .missing, .disabled:
                KitRow(push == .disabled ? "Turn on Mist push" : "Install Mist push", icon: "bell.and.waves.left.and.right",
                       action: installPush) {
                    if working == .push { ProgressView() }
                }
            }
        }
    }

    private func installPush() {
        guard working == nil, let connection else { return }
        let installed = push == .disabled
        Task {
            await run(.push) {
                if !installed {
                    let store = ConnectorStore(connection: connection, agentId: nil)
                    // The gateway may ask to confirm the plugin's capabilities first.
                    if let r = try await store.installPlugin(MistPushPlugin.installRequest, name: "Mist push") {
                        review = r
                        return
                    }
                }
                try await finishPush()
            }
        }
    }

    private func finishPush() async throws {
        guard let connection else { return }
        try await MistPushPlugin.enable(on: connection)
        push = await MistPushPlugin.status(on: connection)
        await model.notifications.bark.sync()
    }

    // MARK: Running

    private func refresh() async {
        guard let connection, connection.state == .connected else { return }
        // Characters without an agent use the gateway default; know it before listing them.
        await model.loadDefaultAgent(on: gatewayID)
        for a in agents {
            skill[a.id] = await AppSkill.status(on: connection, agentId: a.id)
        }
        push = await MistPushPlugin.status(on: connection)
    }

    private func run(_ work: Work, _ body: () async throws -> Void) async {
        guard let connection else { return }
        guard connection.isAdmin else { showAdmin = true; return }
        working = work
        error = nil
        do { try await body() } catch { self.error = error.localizedDescription }
        working = nil
        await refresh()
    }
}
