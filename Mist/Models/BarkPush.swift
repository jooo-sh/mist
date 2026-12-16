import Foundation
import UIKit

/// Optional push notifications through the Bark app (https://bark.day.app), for sideloaded
/// builds that can't use Apple push. Each gateway runs the `mist-push` plugin
/// (`plugins/mist-push/`, installed from Mist setup): Mist registers this phone's Bark key, an encryption key and its
/// characters there, and reports whether Mist is open, so the gateway only sends replies to
/// Bark while Mist is closed. Pushes are encrypted, so Bark's server can't read them.
@MainActor
@Observable
final class BarkPush {
    enum Status: Equatable {
        case off
        case connecting
        case ready(gateways: Int)
        case failed(String)
    }

    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Keys.enabled)
            Task { await sync() }
        }
    }
    private(set) var key: String
    private(set) var server: String
    /// AES-256-CBC key the user pastes into Bark's encryption settings.
    let encryptionKey: String
    private(set) var status: Status = .off
    /// Gateways that answered without the `mist-push` plugin, so settings can offer to install it.
    private(set) var missingPlugin: [UUID] = []

    /// Whether Bark is delivering background notifications, so Mist shouldn't post its own.
    var isDelivering: Bool {
        guard enabled, !key.isEmpty, case .ready(let n) = status, n > 0 else { return false }
        return backgroundReported
    }

    private weak var model: AppModel?
    private let deviceID: String
    private var backgroundReported = false
    private var heartbeat: Task<Void, Never>?

    private enum Keys {
        static let enabled = "bark.enabled"
        static let key = "bark.key"
        static let server = "bark.server"
        static let encryptionKey = "bark.encryptionKey"
        static let deviceID = "bark.deviceID"
    }

    static let defaultServer = "https://api.day.app"

    init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: Keys.enabled)
        key = d.string(forKey: Keys.key) ?? ""
        server = d.string(forKey: Keys.server) ?? Self.defaultServer
        if let k = d.string(forKey: Keys.encryptionKey), k.count == 32 {
            encryptionKey = k
        } else {
            encryptionKey = Self.randomString(32)
            d.set(encryptionKey, forKey: Keys.encryptionKey)
        }
        if let id = d.string(forKey: Keys.deviceID) {
            deviceID = id
        } else {
            deviceID = UUID().uuidString
            d.set(deviceID, forKey: Keys.deviceID)
        }
    }

    func bind(to model: AppModel) {
        self.model = model
    }

    /// Accepts the bare key or the whole URL Bark shows (`https://api.day.app/<key>/...`).
    @discardableResult
    func setKey(_ input: String) -> Bool {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var newKey = trimmed
        var newServer = Self.defaultServer
        if let url = URL(string: trimmed), let scheme = url.scheme, scheme.hasPrefix("http"), let host = url.host() {
            let parts = url.pathComponents.filter { $0 != "/" }
            guard let first = parts.first else { return false }
            newKey = first
            newServer = "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")"
        }
        guard newKey.range(of: #"^[A-Za-z0-9_-]{6,128}$"#, options: .regularExpression) != nil else { return false }
        key = newKey
        server = newServer
        UserDefaults.standard.set(key, forKey: Keys.key)
        UserDefaults.standard.set(server, forKey: Keys.server)
        Task { await sync() }
        return true
    }

    // MARK: - Gateway registration

    /// Registers (or unregisters) this phone with every gateway that has characters.
    func sync() async {
        guard let model else { return }
        let gateways = model.store.profiles.filter { p in model.characters.characters.contains { $0.gatewayID == p.id } }
        guard enabled, !key.isEmpty, model.notifications.isEnabled else {
            for p in gateways { _ = try? await post(p, "register", ["deviceId": deviceID, "enabled": false]) }
            status = .off
            return
        }
        status = .connecting
        var ok = 0
        var lastError: String?
        var missing: [UUID] = []
        defer { missingPlugin = missing }
        for p in gateways {
            guard let base = p.httpBaseURL else { continue }
            // Hidden characters are left out, so the gateway has no name or photo to push for them.
            let characters: [[String: Any]] = model.characters.visible
                .filter { $0.gatewayID == p.id }
                .map { c in
                    var entry: [String: Any] = [
                        "characterId": c.id.uuidString,
                        "agentId": model.agentID(for: c),
                        "name": c.displayName,
                        "muted": model.notifications.isMuted(c.id),
                    ]
                    if let png = NotificationManager.makeAvatarPNGData(photo: model.characters.photos[c.id], color: c.color) {
                        entry["avatarPNG"] = png.base64EncodedString()
                    }
                    return entry
                }
            let body: [String: Any] = [
                "deviceId": deviceID,
                "key": key,
                "server": server,
                "encryptionKey": encryptionKey,
                "baseURL": base.absoluteString,
                "characters": characters,
            ]
            do {
                _ = try await post(p, "register", body)
                ok += 1
            } catch {
                if (error as? PushError)?.missingPlugin == true { missing.append(p.id) }
                lastError = "\(p.name): \(error.localizedDescription)"
            }
        }
        if ok > 0 {
            status = .ready(gateways: ok)
            await reportForeground(UIApplication.shared.applicationState == .active)
        } else {
            status = .failed(lastError ?? "No gateways with characters")
        }
    }

    /// Mist opened or closed. While open, a heartbeat keeps the gateway from pushing.
    func sceneChanged(active: Bool) {
        heartbeat?.cancel()
        guard enabled, !key.isEmpty else { return }
        if active {
            heartbeat = Task { [weak self] in
                await self?.sync()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { return }
                    await self?.reportForeground(true)
                }
            }
        } else {
            let bg = UIApplication.shared.beginBackgroundTask(withName: "MistBarkPresence")
            Task {
                await reportForeground(false)
                UIApplication.shared.endBackgroundTask(bg)
            }
        }
    }

    private func reportForeground(_ foreground: Bool) async {
        guard let model, case .ready = status else { return }
        var reached = false
        for p in model.store.profiles where model.characters.characters.contains(where: { $0.gatewayID == p.id }) {
            if (try? await post(p, "presence", ["deviceId": deviceID, "foreground": foreground])) != nil { reached = true }
        }
        backgroundReported = !foreground && reached
    }

    /// Sends a test push through the active character's gateway. Returns an error message.
    func sendTest() async -> String? {
        guard let model, let c = model.activeCharacter ?? model.characters.visible.first,
              let p = model.profile(for: c) else { return "No character to test with" }
        await sync()
        do {
            _ = try await post(p, "test", ["deviceId": deviceID, "characterId": c.id.uuidString])
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - HTTP

    private struct PushError: LocalizedError {
        let errorDescription: String?
        var missingPlugin = false
    }

    private func post(_ profile: GatewayProfile, _ path: String, _ body: [String: Any]) async throws -> Data {
        guard let base = profile.httpBaseURL else { throw PushError(errorDescription: "Invalid gateway URL") }
        var req = URLRequest(url: base.appending(path: "mist/push/\(path)"))
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = profile.token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if (200..<300).contains(code), json?["ok"] as? Bool == true { return data }
        if let message = json?["error"] as? String { throw PushError(errorDescription: message) }
        if code == 401 || code == 403 { throw PushError(errorDescription: "The gateway refused the token") }
        // Anything else (the gateway's web page, a bare 404) means the plugin isn't there.
        throw PushError(errorDescription: "Mist push isn't installed on this gateway", missingPlugin: true)
    }

    private static func randomString(_ n: Int) -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<n).map { _ in chars.randomElement(using: &rng)! })
    }
}
