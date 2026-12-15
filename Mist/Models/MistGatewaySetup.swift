import CryptoKit
import Foundation

/// The `mist-app` skill that ships inside the app (`skills/mist-app/SKILL.md`). It tells agents how
/// Mist shows replies: bubbles, reactions, voice notes and native components. Mist installs it on
/// each agent itself, so a gateway needs no manual setup.
@MainActor
enum AppSkill {
    static let slug = "mist-app"

    enum Status: String {
        /// Not checked yet, or the gateway couldn't say.
        case unknown
        case missing
        /// Installed, but a different version from the one this build ships.
        case outdated
        case installed

        /// Whether the agent has the skill, so messages can carry the `[via mist app]` tag.
        var isPresent: Bool { self == .installed || self == .outdated }
    }

    static let content: Data? = Bundle.main.url(forResource: "SKILL", withExtension: "md").flatMap { try? Data(contentsOf: $0) }
    private static let contentHash: String? = content.map(sha256Hex)

    // MARK: Status

    private static func statusKey(_ gatewayID: UUID, _ agentId: String) -> String { "appSkill.status.\(gatewayID.uuidString).\(agentId)" }
    private static func hashKey(_ gatewayID: UUID, _ agentId: String) -> String { "appSkill.hash.\(gatewayID.uuidString).\(agentId)" }

    /// Last known status, so the first message after launch is tagged correctly before the
    /// gateway answers.
    static func cachedStatus(gatewayID: UUID, agentId: String) -> Status {
        UserDefaults.standard.string(forKey: statusKey(gatewayID, agentId)).flatMap(Status.init) ?? .unknown
    }

    /// Asks the gateway whether the agent has the skill. Keeps the cached answer when it can't.
    static func status(on connection: GatewayConnection, agentId: String) async -> Status {
        let gatewayID = connection.profile.id
        guard let r = try? await connection.request("skills.status", ["agentId": .string(agentId)]) else {
            return cachedStatus(gatewayID: gatewayID, agentId: agentId)
        }
        let skill = (r["skills"]?.array ?? []).first { ($0["skillKey"]?.string ?? $0["name"]?.string) == slug || $0["name"]?.string == slug }
        let status: Status
        if let skill, skill["disabled"]?.bool != true {
            status = await versionStatus(of: skill, on: connection, gatewayID: gatewayID, agentId: agentId)
        } else {
            status = .missing
        }
        UserDefaults.standard.set(status.rawValue, forKey: statusKey(gatewayID, agentId))
        return status
    }

    /// Compares the installed `SKILL.md` with the bundled one. Copies installed by hand count
    /// too. When the gateway can't share the file (`skills.files.get` is 2026.10+), an installed
    /// copy is trusted rather than flagged.
    private static func versionStatus(of skill: JSONValue, on connection: GatewayConnection, gatewayID: UUID, agentId: String) async -> Status {
        let recorded = UserDefaults.standard.string(forKey: hashKey(gatewayID, agentId))
        guard let contentHash else { return .installed }
        let path = skill["filePath"]?.string ?? skill["baseDir"]?.string.map { "\($0)/SKILL.md" }
        guard let path,
              let f = try? await connection.request("skills.files.get", ["agentId": .string(agentId), "path": .string(path)]),
              let text = f["content"]?.string else {
            return recorded == nil || recorded == contentHash ? .installed : .outdated
        }
        let installed = sha256Hex(Data(text.utf8))
        UserDefaults.standard.set(installed, forKey: hashKey(gatewayID, agentId))
        return installed == contentHash ? .installed : .outdated
    }

    // MARK: Install

    /// Uploads the bundled skill and installs it into each agent's workspace. Needs `operator.admin`.
    /// Uploaded skills are off by default (`skills.install.allowUploadedArchives`), so this turns
    /// them on for the install and back off afterwards.
    static func install(on connection: GatewayConnection, agentIds: [String]) async throws {
        guard let content, let contentHash else {
            throw GatewayError(code: "MISSING", message: "This build of Mist is missing its skill file.", details: nil)
        }
        let archive = StoredZip.make(["SKILL.md": content])
        let archiveHash = sha256Hex(archive)
        let gatewayID = connection.profile.id

        let wasAllowed = try await uploadsAllowed(connection)
        if !wasAllowed { try await setUploadsAllowed(true, on: connection) }
        do {
            for agent in agentIds {
                try await upload(archive, sha256: archiveHash, agentId: agent, on: connection)
                UserDefaults.standard.set(contentHash, forKey: hashKey(gatewayID, agent))
                UserDefaults.standard.set(Status.installed.rawValue, forKey: statusKey(gatewayID, agent))
            }
        } catch {
            if !wasAllowed { try? await setUploadsAllowed(false, on: connection) }
            throw error
        }
        if !wasAllowed { try? await setUploadsAllowed(false, on: connection) }
    }

    private static func upload(_ archive: Data, sha256: String, agentId: String, on connection: GatewayConnection) async throws {
        // The setting can take a moment to reach the running gateway, or reload it.
        let begin = try await retrying {
            try await connection.request("skills.upload.begin", [
                "kind": "skill-archive", "slug": .string(slug), "sizeBytes": .number(Double(archive.count)),
                "sha256": .string(sha256), "force": true,
            ])
        }
        guard let uploadId = begin["uploadId"]?.string else {
            throw GatewayError(code: "INVALID_RESPONSE", message: "The gateway didn't start the upload.", details: nil)
        }
        _ = try await connection.request("skills.upload.chunk", [
            "uploadId": .string(uploadId), "offset": 0, "dataBase64": .string(archive.base64EncodedString()),
        ])
        _ = try await connection.request("skills.upload.commit", ["uploadId": .string(uploadId), "sha256": .string(sha256)])
        // `force` updates an existing copy and installs a new one alike.
        _ = try await connection.request("skills.install", [
            "source": "upload", "uploadId": .string(uploadId), "slug": .string(slug), "force": true,
            "sha256": .string(sha256), "agentId": .string(agentId), "timeoutMs": 90_000,
        ], timeout: .seconds(100))
    }

    private static func uploadsAllowed(_ connection: GatewayConnection) async throws -> Bool {
        let snap = try await connection.request("config.get", [:])
        let cfg = snap["sourceConfig"] ?? snap["config"] ?? .null
        return cfg["skills"]?["install"]?["allowUploadedArchives"]?.bool == true
    }

    private static func setUploadsAllowed(_ allowed: Bool, on connection: GatewayConnection) async throws {
        try await GatewayConfig.patch(
            ["skills": ["install": ["allowUploadedArchives": .bool(allowed)]]],
            note: "Mist: \(allowed ? "allow" : "disallow") uploaded skills", on: connection)
    }
}

/// The optional `mist-push` gateway plugin that sends Bark notifications while Mist is closed.
/// It lives in its own public repo because gateways only install plugins from remote sources.
@MainActor
enum MistPushPlugin {
    static let id = "mist-push"
    static let installRequest: JSONValue = ["source": "git", "spec": "git:github.com/jooo-sh/mist-push"]

    enum Status { case unknown, missing, disabled, ready }

    static func status(on connection: GatewayConnection) async -> Status {
        guard let r = try? await connection.request("plugins.list", [:]) else { return .unknown }
        guard let p = (r["plugins"]?.array ?? []).first(where: { $0["id"]?.string == id && $0["installed"]?.bool != false }) else {
            return .missing
        }
        return p["enabled"]?.bool == false ? .disabled : .ready
    }

    /// Turns the plugin on with the conversation access it needs to read finished replies.
    static func enable(on connection: GatewayConnection) async throws {
        try await GatewayConfig.patch(
            ["plugins": ["entries": [id: ["enabled": true, "hooks": ["allowConversationAccess": true]]]]],
            note: "Mist: enable \(id)", on: connection)
    }
}

@MainActor
enum GatewayConfig {
    /// Merges a partial config, guarded by the current hash so a concurrent edit isn't lost.
    static func patch(_ patch: JSONValue, note: String, on connection: GatewayConnection) async throws {
        let snap = try await connection.request("config.get", [:])
        let raw = String(decoding: try JSONEncoder().encode(patch), as: UTF8.self)
        var params: [String: JSONValue] = ["raw": .string(raw), "note": .string(note)]
        if let hash = snap["hash"]?.string { params["baseHash"] = .string(hash) }
        _ = try await connection.request("config.patch", .object(params), timeout: .seconds(90))
        try await waitUntilConnected(connection)
    }

    /// Some config changes reload the gateway; give the connection time to come back.
    static func waitUntilConnected(_ connection: GatewayConnection) async throws {
        try await Task.sleep(for: .milliseconds(500))
        for _ in 0..<60 {
            if connection.state == .connected { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw GatewayError(code: "NOT_CONNECTED", message: "Lost the connection to the gateway.", details: nil)
    }
}

/// Retries a request a few times, for the moments right after a config change.
@MainActor
private func retrying(_ attempts: Int = 5, _ body: () async throws -> JSONValue) async throws -> JSONValue {
    var last: Error?
    for i in 0..<attempts {
        do { return try await body() } catch {
            last = error
            try await Task.sleep(for: .seconds(1 + i))
        }
    }
    throw last!
}

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// A minimal uncompressed ("stored") ZIP archive, enough for a skill folder.
enum StoredZip {
    static func make(_ files: [String: Data]) -> Data {
        var out = Data()
        var central = Data()
        for (name, data) in files.sorted(by: { $0.key < $1.key }) {
            let nameData = Data(name.utf8)
            let crc = crc32(data)
            let offset = UInt32(out.count)
            out.append(le32: 0x0403_4b50)
            out.append(le16: 20); out.append(le16: 0); out.append(le16: 0)     // version, flags, stored
            out.append(le16: 0); out.append(le16: 0x21)                        // 1980-01-01 00:00
            out.append(le32: crc); out.append(le32: UInt32(data.count)); out.append(le32: UInt32(data.count))
            out.append(le16: UInt16(nameData.count)); out.append(le16: 0)
            out.append(nameData); out.append(data)

            central.append(le32: 0x0201_4b50)
            central.append(le16: 0x0314); central.append(le16: 20)             // made by Unix, needs 2.0
            central.append(le16: 0); central.append(le16: 0)
            central.append(le16: 0); central.append(le16: 0x21)
            central.append(le32: crc); central.append(le32: UInt32(data.count)); central.append(le32: UInt32(data.count))
            central.append(le16: UInt16(nameData.count)); central.append(le16: 0); central.append(le16: 0)
            central.append(le16: 0); central.append(le16: 0)
            central.append(le32: 0o100644 << 16)                               // regular file, rw-r--r--
            central.append(le32: offset)
            central.append(nameData)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.append(le32: 0x0605_4b50)
        out.append(le16: 0); out.append(le16: 0)
        out.append(le16: UInt16(files.count)); out.append(le16: UInt16(files.count))
        out.append(le32: UInt32(central.count)); out.append(le32: centralOffset)
        out.append(le16: 0)
        return out
    }

    private static let table: [UInt32] = (0..<256).map { i in
        (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { c, b in table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
    }
}

private extension Data {
    mutating func append(le16 v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func append(le32 v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
