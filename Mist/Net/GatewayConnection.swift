import Foundation
import KeychainAccess
import UIKit

struct GatewayError: LocalizedError {
    let code: String
    let message: String
    let details: JSONValue?
    var errorDescription: String? { message.isEmpty ? code : message }
}

/// One WebSocket connection to one OpenClaw gateway (protocol v4, operator role).
@MainActor
@Observable
final class GatewayConnection {
    enum State: Equatable {
        case idle
        case connecting
        case connected
        case pairing(requestId: String?)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var attachmentLimits: (image: Int, file: Int) = (6_291_456, 19_000_000)
    /// Scopes the gateway actually granted this connection (`hello-ok.auth.scopes`).
    private(set) var grantedScopes: Set<String> = []
    /// Installing plugins, skills and MCP servers needs `operator.admin`.
    var isAdmin: Bool { grantedScopes.contains(Self.adminScope) }

    let profile: GatewayProfile
    private let identity: DeviceIdentity
    private var task: URLSessionWebSocketTask?
    private var receiveLoop: Task<Void, Never>?
    private var pingLoop: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var pending: [String: CheckedContinuation<JSONValue, Error>] = [:]
    private var listeners: [UUID: (String, JSONValue) -> Void] = [:]
    private var connectListeners: [UUID: () -> Void] = [:]
    private var attempt = 0
    private var wantsConnection = false

    static let scopes = ["operator.read", "operator.write", "operator.approvals"]
    static let adminScope = "operator.admin"

    /// Admin is only requested on connect once this device has been approved for it, because a
    /// connect that asks for unapproved scopes is refused until someone approves it on the host.
    private var adminKey: String { "adminScopes.\(profile.id.uuidString)" }
    private var wantsAdmin: Bool {
        get { UserDefaults.standard.bool(forKey: adminKey) }
        set { UserDefaults.standard.set(newValue, forKey: adminKey) }
    }
    private var requestedScopes: [String] { wantsAdmin ? Self.scopes + [Self.adminScope] : Self.scopes }
    static let clientId = "openclaw-ios"
    static let clientMode = "ui"

    init(profile: GatewayProfile, identity: DeviceIdentity) {
        self.profile = profile
        self.identity = identity
    }

    // MARK: Lifecycle

    func start() {
        wantsConnection = true
        guard task == nil else { return }
        open()
    }

    func stop() {
        wantsConnection = false
        reconnectTask?.cancel()
        teardown(reason: "Disconnected")
        state = .idle
    }

    func reconnectNow() {
        wantsConnection = true
        attempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        teardown(reason: "Reconnecting")
        open()
    }

    /// Called when the app returns to the foreground. Avoids tearing down an active
    /// connection attempt, reconnects immediately if disconnected or waiting on backoff,
    /// and pings an ostensibly connected socket to detect half-open connections.
    func handleForeground(onAlive: @escaping () -> Void) {
        guard wantsConnection else { return }
        switch state {
        case .connecting:
            if task == nil { reconnectNow() }
        case .idle, .failed, .pairing:
            reconnectNow()
        case .connected:
            guard let t = task else {
                reconnectNow()
                return
            }
            t.sendPing { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self, self.task === t else { return }
                    if error != nil {
                        self.reconnectNow()
                    } else {
                        onAlive()
                    }
                }
            }
        }
    }

    private func open() {
        guard let url = profile.websocketURL else {
            state = .failed("Invalid gateway URL")
            return
        }
        state = .connecting
        let t = URLSession.shared.webSocketTask(with: url)
        t.maximumMessageSize = 32 * 1024 * 1024
        task = t
        t.resume()
        receiveLoop = Task { [weak self] in await self?.receive(on: t) }
    }

    private func teardown(reason: String) {
        receiveLoop?.cancel(); receiveLoop = nil
        pingLoop?.cancel(); pingLoop = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        let waiting = pending
        pending.removeAll()
        for (_, c) in waiting { c.resume(throwing: GatewayError(code: "DISCONNECTED", message: reason, details: nil)) }
    }

    private func scheduleReconnect() {
        guard wantsConnection else { return }
        attempt += 1
        let delay = min(30.0, pow(1.7, Double(attempt)))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.wantsConnection, self.task == nil else { return }
            self.open()
        }
    }

    // MARK: Events

    @discardableResult
    func onEvent(_ handler: @escaping (String, JSONValue) -> Void) -> UUID {
        let id = UUID(); listeners[id] = handler; return id
    }

    @discardableResult
    func onConnected(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID(); connectListeners[id] = handler; return id
    }

    func removeListener(_ id: UUID) {
        listeners[id] = nil
        connectListeners[id] = nil
    }

    // MARK: RPC

    func request(_ method: String, _ params: JSONValue = [:], timeout: Duration = .seconds(60)) async throws -> JSONValue {
        guard let task else { throw GatewayError(code: "DISCONNECTED", message: "Not connected", details: nil) }
        let id = UUID().uuidString
        let frame: JSONValue = ["type": "req", "id": .string(id), "method": .string(method), "params": params]
        let data = try JSONEncoder().encode(frame)
        return try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            task.send(.string(String(decoding: data, as: UTF8.self))) { [weak self] error in
                guard let error else { return }
                Task { @MainActor in self?.fail(id, error) }
            }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.fail(id, GatewayError(code: "TIMEOUT", message: "\(method) timed out", details: nil))
            }
        }
    }

    private func fail(_ id: String, _ error: Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    // MARK: Receive

    private func receive(on t: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await t.receive()
                guard let frame = await Self.decode(message) else { continue }
                await handle(frame, on: t)
            } catch {
                guard task === t else { return }
                let reason = (error as NSError).localizedDescription
                teardown(reason: reason)
                if case .pairing = state {} else { state = .failed(reason) }
                scheduleReconnect()
                return
            }
        }
    }

    /// Decodes a frame off the main thread. History replies can be hundreds of KB, and decoding
    /// them on the main thread stalls scrolling. Frames are still handled one at a time, in order.
    private nonisolated static func decode(_ message: URLSessionWebSocketTask.Message) async -> JSONValue? {
        await Task.detached(priority: .userInitiated) { () -> JSONValue? in
            let data: Data
            switch message {
            case .string(let s): data = Data(s.utf8)
            case .data(let d): data = d
            @unknown default: return nil
            }
            return try? JSONDecoder().decode(JSONValue.self, from: data)
        }.value
    }

    private func handle(_ frame: JSONValue, on t: URLSessionWebSocketTask) async {
        switch frame["type"]?.string {
        case "event":
            guard let name = frame["event"]?.string else { return }
            let payload = frame["payload"] ?? .null
            if name == "connect.challenge" {
                // Not awaited: the connect reply arrives through this same receive loop.
                Task { await self.sendConnect(challenge: payload, on: t) }
                return
            }
            #if DEBUG
            if ProcessInfo.processInfo.environment["MIST_LOG_EVENTS"] != nil {
                print("EVT \(Date().timeIntervalSince1970) \(name) \(String(payload.compactDescription.replacingOccurrences(of: "\n", with: " ").prefix(600)))")
            }
            #endif
            for l in listeners.values { l(name, payload) }
        case "res":
            guard let id = frame["id"]?.string, let cont = pending.removeValue(forKey: id) else { return }
            if frame["ok"]?.bool == true {
                cont.resume(returning: frame["payload"] ?? .null)
            } else {
                let err = frame["error"]
                cont.resume(throwing: GatewayError(code: err?["code"]?.string ?? "ERROR",
                                                   message: err?["message"]?.string ?? "Request failed",
                                                   details: err?["details"]))
            }
        default: break
        }
    }

    // MARK: Admin access

    /// Set when a reconnect that asked for admin was refused, so the UI can say it isn't approved yet.
    private(set) var adminProbeFailed = false

    /// Files a scope-upgrade request over this live connection. Returns the request id to approve
    /// on the host with `openclaw devices approve <id>`.
    func requestAdminAccess() async throws -> String {
        adminProbeFailed = false
        let scopes = Array(Set(Self.scopes).union(grantedScopes).union([Self.adminScope])).sorted()
        let r = try await request("device.scopes.requestUpgrade", ["scopes": .array(scopes.map { .string($0) })])
        guard let id = r["requestId"]?.string else {
            throw GatewayError(code: "INVALID_RESPONSE", message: "The gateway didn't return a request id", details: nil)
        }
        return id
    }

    /// Waits for the host to approve the request, stores the rotated device token and reconnects
    /// with admin access.
    func waitForAdminApproval(requestId: String) async throws {
        let r = try await request("device.scopes.waitUpgrade", ["requestId": .string(requestId)], timeout: .seconds(900))
        guard r["status"]?.string == "approved" else {
            throw GatewayError(code: "REJECTED", message: "The request was rejected on the gateway host.", details: nil)
        }
        if let token = r["deviceToken"]?.string { try? Keychain.mist.set(token, key: deviceTokenKey) }
        wantsAdmin = true
        reconnectNow()
    }

    /// For when approval happened while Mist wasn't waiting: reconnect asking for admin. If the
    /// gateway refuses, the connection falls back to normal scopes and `adminProbeFailed` is set.
    func retryWithAdmin() {
        adminProbeFailed = false
        wantsAdmin = true
        reconnectNow()
    }

    // MARK: Handshake

    private var deviceTokenKey: String { "deviceToken.\(profile.id.uuidString)" }

    private func sendConnect(challenge: JSONValue, on t: URLSessionWebSocketTask) async {
        guard task === t else { return }
        guard let nonce = challenge["nonce"]?.string, let ts = challenge["ts"]?.int else {
            state = .failed("Gateway sent an invalid challenge")
            return
        }
        let sharedToken = profile.token
        let scopes = requestedScopes
        let storedDeviceToken = try? Keychain.mist.get(deviceTokenKey)
        let authToken = sharedToken ?? storedDeviceToken
        let platform = "ios"
        let family = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let payload = DeviceIdentity.authPayload(
            deviceId: identity.deviceId, clientId: Self.clientId, clientMode: Self.clientMode,
            role: "operator", scopes: scopes, signedAtMs: ts, token: authToken, nonce: nonce,
            platform: platform, deviceFamily: family)
        guard let signature = try? identity.sign(payload) else {
            state = .failed("Could not sign device proof")
            return
        }
        var auth: [String: JSONValue] = [:]
        if let authToken { auth["token"] = .string(authToken) }
        if sharedToken != nil, let storedDeviceToken { auth["deviceToken"] = .string(storedDeviceToken) }

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let params: JSONValue = [
            "minProtocol": 4, "maxProtocol": 4,
            "client": [
                "id": .string(Self.clientId), "displayName": "Mist", "version": .string(version),
                "platform": .string(platform), "deviceFamily": .string(family), "mode": .string(Self.clientMode),
                "timeZone": .string(TimeZone.current.identifier),
            ],
            "role": "operator",
            "scopes": .array(scopes.map { .string($0) }),
            "caps": ["tool-events", "chat-only-assistant-text"],
            "auth": .object(auth),
            "locale": .string(Locale.current.identifier.replacingOccurrences(of: "_", with: "-")),
            "userAgent": .string("mist-ios/\(version)"),
            "device": [
                "id": .string(identity.deviceId), "publicKey": .string(identity.publicKeyBase64URL),
                "signature": .string(signature), "signedAt": .number(Double(ts)), "nonce": .string(nonce),
            ],
        ]

        do {
            let hello = try await request("connect", params, timeout: .seconds(30))
            guard task === t else { return }
            if let token = hello["auth"]?["deviceToken"]?.string {
                try? Keychain.mist.set(token, key: deviceTokenKey)
            }
            grantedScopes = Set(hello["auth"]?["scopes"]?.array?.compactMap(\.string) ?? scopes)
            if let a = hello["policy"]?["attachments"] {
                attachmentLimits = (a["maxImageBytes"]?.int ?? attachmentLimits.image, a["maxBytes"]?.int ?? attachmentLimits.file)
            }
            attempt = 0
            state = .connected
            startPing(on: t)
            for l in connectListeners.values { l() }
        } catch let e as GatewayError {
            guard task === t else { return }
            let detailCode = e.details?["code"]?.string ?? e.code
            let needsPairing = detailCode == "PAIRING_REQUIRED" || e.code == "NOT_PAIRED"
            if needsPairing, scopes.contains(Self.adminScope) {
                // Admin was revoked or never approved: drop back to the normal scopes so chat keeps working.
                wantsAdmin = false
                adminProbeFailed = true
                teardown(reason: e.message)
                attempt = 0
                open()
                return
            }
            if needsPairing {
                state = .pairing(requestId: e.details?["requestId"]?.string)
            } else {
                state = .failed(e.message)
            }
            teardown(reason: e.message)
            scheduleReconnect()
        } catch {
            guard task === t else { return }
            state = .failed(error.localizedDescription)
            teardown(reason: error.localizedDescription)
            scheduleReconnect()
        }
    }

    private func startPing(on t: URLSessionWebSocketTask) {
        pingLoop?.cancel()
        pingLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self, self.task === t else { return }
                t.sendPing { [weak self] error in
                    guard let error else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.task === t else { return }
                        let reason = (error as NSError).localizedDescription
                        self.teardown(reason: reason)
                        self.state = .failed(reason)
                        self.scheduleReconnect()
                    }
                }
            }
        }
    }
}
