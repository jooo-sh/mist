import Foundation
import KeychainAccess

/// A saved OpenClaw gateway. The token lives in the Keychain, not in UserDefaults.
struct GatewayProfile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var url: String

    var token: String? {
        let t = try? Keychain.mist.get("token.\(id.uuidString)")
        return (t?.isEmpty ?? true) ? nil : t
    }

    func setToken(_ value: String?) {
        if let value, !value.isEmpty {
            try? Keychain.mist.set(value, key: "token.\(id.uuidString)")
        } else {
            try? Keychain.mist.remove("token.\(id.uuidString)")
        }
    }

    func forgetSecrets() {
        try? Keychain.mist.remove("token.\(id.uuidString)")
        try? Keychain.mist.remove("deviceToken.\(id.uuidString)")
    }

    /// Accepts `wss://host`, `https://host`, `host.ts.net`, or `100.x.y.z:18789`.
    var websocketURL: URL? {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("https://") { s = "wss://" + s.dropFirst(8) }
        else if s.hasPrefix("http://") { s = "ws://" + s.dropFirst(7) }
        else if !s.hasPrefix("ws://") && !s.hasPrefix("wss://") {
            let host = s.split(separator: ":").first.map(String.init) ?? s
            let isPlainIP = host.allSatisfy { $0.isNumber || $0 == "." }
            let isLocal = host == "localhost" || isPlainIP
            s = (isLocal ? "ws://" : "wss://") + s
        }
        return URL(string: s)
    }

    /// Matching HTTP(S) base URL for authenticated gateway media endpoints (e.g. `/api/chat/media/...`).
    var httpBaseURL: URL? {
        guard let ws = websocketURL, var comps = URLComponents(url: ws, resolvingAgainstBaseURL: false) else { return nil }
        if comps.scheme == "wss" { comps.scheme = "https" }
        else if comps.scheme == "ws" { comps.scheme = "http" }
        comps.path = ""
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }
}

@MainActor
@Observable
final class GatewayStore {
    private(set) var profiles: [GatewayProfile] = []
    var activeID: UUID? {
        didSet { UserDefaults.standard.set(activeID?.uuidString, forKey: "activeGateway") }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: "gateways"),
           let list = try? JSONDecoder().decode([GatewayProfile].self, from: data) {
            profiles = list
        }
        activeID = UserDefaults.standard.string(forKey: "activeGateway").flatMap(UUID.init) ?? profiles.first?.id
        if let id = activeID, !profiles.contains(where: { $0.id == id }) { activeID = profiles.first?.id }
    }

    var active: GatewayProfile? { profiles.first { $0.id == activeID } }

    func upsert(_ profile: GatewayProfile) {
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile }
        else { profiles.append(profile) }
        if activeID == nil { activeID = profile.id }
        save()
    }

    func remove(_ profile: GatewayProfile) {
        profile.forgetSecrets()
        profiles.removeAll { $0.id == profile.id }
        if activeID == profile.id { activeID = profiles.first?.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: "gateways") }
    }
}
