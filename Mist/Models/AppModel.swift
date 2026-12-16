import Foundation
import Intents
import UIKit

/// One connection per gateway, shared by every character on it; only the active gateway stays
/// connected, so switching between characters on the same gateway is instant.
@MainActor
@Observable
final class AppModel {
    let store = GatewayStore()
    let characters: CharacterStore
    let reactions = ReactionStore()
    let notifications = NotificationManager()
    let identity = DeviceIdentity.loadOrCreate()
    private var chats: [UUID: GatewayChat] = [:]
    private var connections: [UUID: GatewayConnection] = [:]

    enum DrawerTab: String, CaseIterable { case chats = "Chats", activity = "Activity" }

    var drawerOpen = false
    /// Wide windows (Mac, iPad) keep the chat list docked beside the chat instead of in a drawer.
    var splitLayout = false
    /// Current window size, so Mac sheets can size themselves to fit inside it.
    var windowSize: CGSize = .zero
    var drawerTab: DrawerTab = .chats
    /// Last main-chat line per character, cached so the Chats list shows it while disconnected.
    private(set) var previews: [UUID: ChatPreview] = [:]
    var editing: GatewayProfile?
    var editingCharacter: Character?
    var showingContact = false
    var showingSettings = false
    /// The gateway whose connectors are open.
    var connectors: ConnectorsTarget?
    /// The gateway whose agents are being set up as characters (onboarding step two).
    var agentSetup: AgentSetupTarget?
    /// Set by the gateway editor so agent setup opens once its sheet has finished dismissing.
    var pendingAgentSetup: UUID?
    /// Set by settings so connectors open once its sheet has finished dismissing.
    var pendingConnectors: ConnectorsTarget?
    /// The gateway being set up for Mist's skill and push plugin.
    var mistSetup: MistSetupTarget?
    /// Set by another sheet so Mist setup opens once that sheet has finished dismissing.
    var pendingMistSetup: UUID?

    /// Opens Mist setup if another sheet asked for it while closing.
    func presentPendingSheets() {
        presentPendingAgentSetup()
        if let id = pendingMistSetup {
            pendingMistSetup = nil
            mistSetup = MistSetupTarget(gatewayID: id)
        }
    }

    /// Re-checks the `mist-app` skill for every open chat on a gateway, after installing it.
    func refreshAppSkill(on gatewayID: UUID) async {
        for c in chats.values where c.connection.profile.id == gatewayID { await c.refreshAppSkill() }
    }

    /// Connectors for the active character's gateway (or the first one).
    func openConnectors(gatewayID: UUID? = nil) {
        guard let id = gatewayID ?? activeCharacter?.gatewayID ?? store.profiles.first?.id else { return }
        let agent = activeCharacter?.gatewayID == id ? activeCharacter?.agentId : characters.visible.first { $0.gatewayID == id }?.agentId
        connectors = ConnectorsTarget(gatewayID: id, agentId: agent)
    }

    init() {
        characters = CharacterStore(gateways: store)
        if let data = UserDefaults.standard.data(forKey: "previews"),
           let p = try? JSONDecoder().decode([UUID: ChatPreview].self, from: data) {
            previews = p
        }
        notifications.bind(to: self)
        if let active = characters.active { _ = chat(for: active) }
    }

    private func setPreview(_ text: String?, _ date: Date?, for id: UUID) {
        guard let text, !text.isEmpty else { return }
        let p = ChatPreview(text: text, date: date)
        guard previews[id] != p else { return }
        previews[id] = p
        if let data = try? JSONEncoder().encode(previews) { UserDefaults.standard.set(data, forKey: "previews") }
    }

    var activeCharacter: Character? { characters.active }

    var activeChat: GatewayChat? {
        guard let c = characters.active else { return nil }
        return chat(for: c)
    }

    var hasRunningChat: Bool { chats.values.contains(where: \.isRunning) }

    func profile(for character: Character) -> GatewayProfile? {
        store.profiles.first { $0.id == character.gatewayID }
    }

    private func connection(for profile: GatewayProfile) -> GatewayConnection {
        if let c = connections[profile.id], c.profile == profile { return c }
        connections[profile.id]?.stop()
        let c = GatewayConnection(profile: profile, identity: identity)
        connections[profile.id] = c
        return c
    }

    func chat(for character: Character) -> GatewayChat? {
        guard let profile = profile(for: character) else { return nil }
        let conn = connection(for: profile)
        if let c = chats[character.id], c.connection === conn, c.agentId == character.agentId { return c }
        chats[character.id]?.detach()
        let c = GatewayChat(connection: conn, characterID: character.id, agentId: character.agentId)
        let id = character.id
        c.onMainPreview = { [weak self] text, date in self?.setPreview(text, date, for: id) }
        c.onAssistantReply = { [weak self] text, sessionKey, sessionTitle in
            self?.notifications.notifyAssistantReply(
                characterID: id, rawText: text, reaction: nil,
                sessionKey: sessionKey, sessionTitle: sessionTitle
            )
        }
        c.onUserSent = { [weak self] in self?.notifications.requestAuthorizationIfNeeded() }
        let gatewayID = profile.id
        c.onDefaultAgent = { [weak self] id in self?.setDefaultAgent(id, for: gatewayID) }
        chats[character.id] = c
        // Joining a connection that's already up: load now, there won't be another connect event.
        if conn.state == .connected { c.scheduleBootstrap() }
        return c
    }

    /// The OpenClaw agent a character talks to. A character without one uses the gateway's
    /// default agent; `main` (OpenClaw's own default) is only a last resort before that's known.
    func agentID(for character: Character) -> String {
        character.agentId ?? chats[character.id]?.effectiveAgentId
            ?? character.gatewayID.flatMap { defaultAgents[$0] } ?? "main"
    }

    /// Each gateway's default agent (`agents.list` `defaultId`), remembered across launches.
    private(set) var defaultAgents: [UUID: String] = {
        let raw = UserDefaults.standard.dictionary(forKey: "defaultAgents") as? [String: String] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }()

    func setDefaultAgent(_ id: String?, for gatewayID: UUID) {
        guard let id, !id.isEmpty, defaultAgents[gatewayID] != id else { return }
        defaultAgents[gatewayID] = id
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: defaultAgents.map { ($0.uuidString, $1) }), forKey: "defaultAgents")
    }

    /// Looks up and remembers a connected gateway's default agent.
    func loadDefaultAgent(on gatewayID: UUID) async {
        guard let conn = connections[gatewayID], conn.state == .connected,
              let r = try? await conn.request("agents.list", [:]) else { return }
        setDefaultAgent(r["defaultId"]?.string, for: gatewayID)
    }

    func activate(_ character: Character) {
        characters.activeID = character.id
        notifications.clearDelivered(for: character.id)
        guard let chat = chat(for: character) else { return }
        for c in chats.values { c.isActive = c === chat }
        for (_, conn) in connections where conn !== chat.connection { conn.stop() }
        chat.connection.start()
        if chat.connection.state == .connected, !chat.hasBootstrapped {
            chat.scheduleBootstrap()
        }
    }

    func startActive() {
        if let c = characters.active { activate(c) }
    }

    func handleForeground() {
        guard let c = characters.active else { return }
        guard let chat = chat(for: c) else { return }
        if chat.connection.state == .idle {
            activate(c)
            return
        }
        chat.connection.handleForeground {
            Task { await chat.refreshOnForeground() }
        }
    }

    // MARK: Gateways

    func save(_ profile: GatewayProfile, token: String?) {
        if let token { profile.setToken(token) }
        dropChats(on: profile.id)
        store.upsert(profile)
        characters.applySeed(gatewayID: profile.id)
        startActive()
    }

    func presentPendingAgentSetup() {
        guard let id = pendingAgentSetup else { return }
        pendingAgentSetup = nil
        agentSetup = AgentSetupTarget(gatewayID: id)
    }

    func delete(_ profile: GatewayProfile) {
        dropChats(on: profile.id)
        store.remove(profile)
        startActive()
    }

    private func dropChats(on gatewayID: UUID) {
        for (id, c) in chats where c.connection.profile.id == gatewayID {
            c.detach()
            chats[id] = nil
        }
        connections[gatewayID]?.stop()
        connections[gatewayID] = nil
    }

    // MARK: Characters

    func newCharacter() -> Character {
        let used = Set(characters.characters.map(\.colorHex))
        let color = Character.palette.first { !used.contains($0) } ?? Character.palette.randomElement()!
        return Character(name: "", gatewayID: activeCharacter?.gatewayID ?? store.profiles.first?.id, colorHex: color)
    }

    func save(_ character: Character, photo: UIImage?, removePhoto: Bool) {
        var c = character
        if let photo { characters.setPhoto(photo, for: c.id); c.hasPhoto = true }
        else if removePhoto { characters.setPhoto(nil, for: c.id); c.hasPhoto = false }
        characters.upsert(c)
        if characters.activeID == c.id { activate(c) }
    }

    // MARK: Search

    struct SearchHit: Identifiable, Equatable {
        let id: String
        let character: Character
        let sessionKey: String
        let rowID: String
        let snippet: String
        let isUser: Bool
        let date: Date?
    }

    /// Full-text search of every session on the connected gateways (`sessions.search`), mapped
    /// to visible characters. Gateways that aren't connected right now are skipped.
    func searchMessages(_ query: String) async -> [SearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return [] }
        var hits: [SearchHit] = []
        for (gatewayID, conn) in connections where conn.state == .connected {
            let people = characters.visible.filter { $0.gatewayID == gatewayID }
            guard !people.isEmpty,
                  let r = try? await conn.request("sessions.search", ["query": .string(q), "limit": 40])
            else { continue }
            for row in r["results"]?.array ?? [] {
                guard let key = row["sessionKey"]?.string, let rowID = row["messageId"]?.string else { continue }
                // `agent:<agentId>:<rest>`
                let parts = key.split(separator: ":", maxSplits: 2)
                guard parts.count == 3, parts[0] == "agent",
                      let c = people.first(where: { agentID(for: $0) == parts[1] }) else { continue }
                let snippet = MessageText.previewText(ReplyQuote.split(MessageText.stripVia(row["snippet"]?.string ?? ""))?.body
                                                      ?? MessageText.stripVia(row["snippet"]?.string ?? ""))
                guard !snippet.isEmpty else { continue }
                hits.append(SearchHit(id: "\(gatewayID)|\(rowID)", character: c, sessionKey: key, rowID: rowID,
                                      snippet: snippet, isUser: row["role"]?.string == "user",
                                      date: row["timestamp"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }))
            }
        }
        return hits.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Opens a search hit's chat and scrolls to the message.
    func open(_ hit: SearchHit) {
        drawerOpen = false
        if characters.activeID != hit.character.id { activate(hit.character) }
        guard let chat = chat(for: hit.character) else { return }
        Task {
            // Let the first load finish so it doesn't switch back to the main chat afterwards.
            for _ in 0..<60 where !chat.hasBootstrapped { try? await Task.sleep(for: .milliseconds(100)) }
            if chat.selectedKey != hit.sessionKey { await chat.open(hit.sessionKey) }
            await chat.jump(toRow: hit.rowID)
        }
    }

    /// Takes a character out of the drawer, settings, notifications, Bark pushes and Siri
    /// suggestions until it's unhidden from Settings.
    func hide(_ character: Character) {
        let wasActive = characters.activeID == character.id
        characters.setHidden(true, for: character.id)
        notifications.clearDelivered(for: character.id)
        if notifications.banner?.characterID == character.id { notifications.dismissBanner() }
        // Notifications donate the sender to Siri for suggestions and the share sheet. Older
        // donations can't be singled out, so clear them all; visible characters donate again.
        INInteraction.deleteAll()
        if wasActive {
            showingContact = false
            if let next = characters.active { activate(next) } else { chats[character.id]?.connection.stop() }
        }
        Task { await notifications.bark.sync() }
    }

    func unhide(_ character: Character) {
        characters.setHidden(false, for: character.id)
        if characters.activeID == nil { activate(character) }
        Task { await notifications.bark.sync() }
    }

    func delete(_ character: Character) {
        chats[character.id]?.detach()
        chats[character.id] = nil
        characters.remove(character)
        startActive()
    }

    /// Live state of a gateway's connection (idle when nothing has dialed it).
    func status(ofGateway id: UUID) -> GatewayConnection.State {
        connections[id]?.state ?? .idle
    }

    func status(of character: Character) -> GatewayConnection.State {
        chats[character.id]?.connection.state ?? character.gatewayID.flatMap { connections[$0]?.state } ?? .idle
    }

    /// Agents configured on a gateway, read through any live connection to it.
    func agents(on gatewayID: UUID?) async -> [(id: String, name: String)] {
        guard let gatewayID, let conn = connections[gatewayID], conn.state == .connected,
              let r = try? await conn.request("agents.list", [:]) else { return [] }
        let list = r["agents"]?.array ?? r.array ?? []
        return list.compactMap { a in
            guard let id = a["id"]?.string ?? a["agentId"]?.string else { return nil }
            let name = a["identity"]?["name"]?.string ?? a["name"]?.string ?? id
            return (id, name)
        }
    }

    // MARK: Agent setup

    /// Connects to a gateway without disturbing the active character's connection.
    @discardableResult
    func startConnection(to gatewayID: UUID) -> GatewayConnection? {
        guard let profile = store.profiles.first(where: { $0.id == gatewayID }) else { return nil }
        let conn = connection(for: profile)
        conn.start()
        return conn
    }

    /// Every agent on a connected gateway, with the name, emoji and avatar from its OpenClaw identity.
    func agentDirectory(on gatewayID: UUID) async throws -> [AgentInfo] {
        guard let conn = connections[gatewayID], conn.state == .connected else {
            throw GatewayError(code: "NOT_CONNECTED", message: "Not connected", details: nil)
        }
        let r = try await conn.request("agents.list", [:])
        let defaultId = r["defaultId"]?.string
        setDefaultAgent(defaultId, for: gatewayID)
        let list = r["agents"]?.array ?? r.array ?? []
        return await withTaskGroup(of: (Int, AgentInfo?).self) { group in
            for (i, a) in list.enumerated() {
                group.addTask { @MainActor in
                    guard let id = a["id"]?.string ?? a["agentId"]?.string else { return (i, nil) }
                    let identity = try? await conn.request("agent.identity.get", ["agentId": .string(id)], timeout: .seconds(15))
                    let rawName = identity?["name"]?.string ?? a["identity"]?["name"]?.string ?? a["name"]?.string ?? id
                    let emoji = identity?["emoji"]?.string ?? a["identity"]?["emoji"]?.string
                    let avatar = await Self.loadAvatar(identity?["avatar"]?.string ?? a["identity"]?["avatar"]?.string)
                    return (i, AgentInfo(id: id, name: Self.displayName(rawName), emoji: emoji.flatMap { $0.isEmpty ? nil : $0 },
                                         avatar: avatar, isDefault: id == defaultId))
                }
            }
            var out: [(Int, AgentInfo)] = []
            for await (i, info) in group { if let info { out.append((i, info)) } }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Characters already set up for an agent on this gateway (nil agent id means the default agent).
    func character(for agent: AgentInfo, on gatewayID: UUID) -> Character? {
        characters.characters.first {
            $0.gatewayID == gatewayID && ($0.agentId == agent.id || ($0.agentId == nil && agent.isDefault))
        }
    }

    /// Adds the characters made during agent setup and switches to the first one.
    func addCharacters(_ drafts: [(character: Character, photo: UIImage?)]) {
        for d in drafts {
            var c = d.character
            if let photo = d.photo { characters.setPhoto(photo, for: c.id); c.hasPhoto = true }
            characters.upsert(c)
        }
        if let first = drafts.first?.character { activate(first) }
    }

    /// Lowercase ids like `mist` read better as `Mist`; names with their own casing are kept.
    private static func displayName(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard t == t.lowercased(), let f = t.first else { return t }
        return f.uppercased() + t.dropFirst()
    }

    /// Identity avatars arrive as `data:` URIs or http(s) URLs. Anything else (such as the
    /// one-letter fallback) means the agent has no picture.
    private static func loadAvatar(_ value: String?) async -> UIImage? {
        guard let value, value.count > 4 else { return nil }
        if value.hasPrefix("data:image"), let comma = value.firstIndex(of: ",") {
            return Data(base64Encoded: String(value[value.index(after: comma)...])).flatMap(UIImage.init(data:))
        }
        guard value.hasPrefix("https://") || value.hasPrefix("http://"), let url = URL(string: value) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return nil }
        return UIImage(data: data)
    }
}

struct AgentSetupTarget: Identifiable {
    let gatewayID: UUID
    var id: UUID { gatewayID }
}

struct AgentInfo: Identifiable {
    let id: String
    var name: String
    var emoji: String?
    var avatar: UIImage?
    var isDefault: Bool
}

struct ChatPreview: Codable, Equatable {
    var text: String
    var date: Date?
}
