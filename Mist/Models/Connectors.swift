import Foundation

/// What's installed on one gateway, and the actions that add more: MCP servers, ClawHub plugins
/// and skills, and the API keys skills need. Reads work with normal scopes; every change needs
/// `operator.admin`.
@MainActor
@Observable
final class ConnectorStore {
    struct MCPServer: Identifiable, Hashable {
        var id: String { name }
        let name: String
        let url: String?
        let command: String?
        let enabled: Bool
        let oauth: Bool
        /// `authorized`, `requires-authorization`, `pending-authorization` or `unauthenticated`.
        var authState: String?

        var needsSignIn: Bool { oauth && authState != nil && authState != "authorized" }
        var detail: String { url ?? ([command].compactMap { $0 }.joined(separator: " ")) }
    }

    struct Plugin: Identifiable, Hashable {
        let id: String
        let name: String
        let summary: String
        let version: String?
        let enabled: Bool
        let removable: Bool
        let state: String
        let catalogId: String?
    }

    struct Skill: Identifiable, Hashable {
        var id: String { key }
        let key: String
        let name: String
        let summary: String
        let emoji: String?
        let homepage: URL?
        let bundled: Bool
        let eligible: Bool
        let disabled: Bool
        let missingEnv: [String]
        let missingBins: [String]
        let primaryEnv: String?
        let installers: [(id: String, label: String)]

        static func == (a: Skill, b: Skill) -> Bool { a.key == b.key && a.eligible == b.eligible && a.missingEnv == b.missingEnv }
        func hash(into h: inout Hasher) { h.combine(key) }

        /// Only an API key or env var stands between this skill and working.
        var needsKeyOnly: Bool { !eligible && !disabled && !missingEnv.isEmpty && missingBins.isEmpty }
    }

    struct CatalogItem: Identifiable, Hashable {
        enum Kind: String { case plugin, skill }
        let id: String
        let kind: Kind
        let name: String
        let summary: String
        let author: String?
        let official: Bool
        let installs: Int?
        let installed: Bool
        /// Plugin install request (`source` plus its fields).
        let pluginInstall: JSONValue?
        let pluginId: String?
        /// Skill `installRef`, passed unchanged as `slug`.
        let skillRef: String?
        let imageURL: URL?
        let categories: [String]
        let version: String?

        static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.installed == b.installed }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    /// The gateway wants confirmation before continuing an install.
    struct InstallReview: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        /// Re-runs the same request with the acknowledgment added.
        let retry: () async throws -> Void
    }

    let connection: GatewayConnection
    let agentId: String?

    private(set) var servers: [MCPServer] = []
    private(set) var plugins: [Plugin] = []
    private(set) var skills: [Skill] = []
    private(set) var loading = false
    private(set) var loadError: String?
    private(set) var loadedOnce = false
    /// ClawHub plugin categories with their top listings, in the registry's order.
    private(set) var shelves: [Shelf] = []
    private(set) var shelvesError: String?
    /// Set when an action needs admin access that hasn't been granted; the root view prompts.
    var showAdminPrompt = false
    private var iconsByCatalogId: [String: URL] = [:]

    struct Shelf: Identifiable, Hashable {
        let slug: String
        let label: String
        var items: [CatalogItem]
        var id: String { slug }
    }

    /// True when admin access is in place; otherwise asks the user to approve it.
    func requireAdmin() -> Bool {
        if isAdmin { return true }
        showAdminPrompt = true
        return false
    }

    func iconURL(catalogId: String?) -> URL? { catalogId.flatMap { iconsByCatalogId[$0] } }

    init(connection: GatewayConnection, agentId: String?) {
        self.connection = connection
        self.agentId = agentId
    }

    var isAdmin: Bool { connection.isAdmin }
    var isConnected: Bool { connection.state == .connected }

    /// Skills already on the gateway that only need a key to start working.
    var skillsNeedingKeys: [Skill] { skills.filter(\.needsKeyOnly) }
    /// Skills added from ClawHub or by hand (bundled ones are always there).
    var addedSkills: [Skill] { skills.filter { !$0.bundled } }

    func isInstalled(_ t: ConnectorTemplate) -> Bool {
        switch t.install {
        case .plugin(let id): plugins.contains { $0.id == id }
        default: servers.contains { $0.name == t.serverName }
        }
    }

    // MARK: Loading

    func load() async {
        guard isConnected else { return }
        loading = true
        defer { loading = false; loadedOnce = true }
        loadError = nil
        async let s: Void = loadServers()
        async let p: Void = loadPlugins()
        async let k: Void = loadSkills()
        async let c: Void = shelves.isEmpty ? loadShelves() : ()
        _ = await (s, p, k, c)
    }

    func loadShelves() async {
        do {
            let r = try await connection.request("plugins.catalog.browse", [:], timeout: .seconds(45))
            let items = (r["items"]?.array ?? []).compactMap { Self.parseItem($0, kind: .plugin) }
            let ranks: [String: [String: Int]] = Dictionary(uniqueKeysWithValues: (r["items"]?.array ?? []).compactMap { i in
                guard let id = i["id"]?.string else { return nil }
                return (id, (i["catalog"]?["categoryRanks"]?.object ?? [:]).compactMapValues(\.int))
            })
            for i in items { if let u = i.imageURL { iconsByCatalogId[i.id] = u } }
            let cats = (r["categories"]?.array ?? []).sorted { ($0["order"]?.int ?? 0) < ($1["order"]?.int ?? 0) }
            shelves = cats.compactMap { c in
                guard let slug = c["slug"]?.string else { return nil }
                let list = items.filter { $0.categories.contains(slug) }
                    .sorted { (ranks[$0.id]?[slug] ?? 999) < (ranks[$1.id]?[slug] ?? 999) }
                guard !list.isEmpty else { return nil }
                return Shelf(slug: slug, label: c["label"]?.string ?? ConnectorStore.humanize(slug), items: list)
            }
            shelvesError = nil
        } catch {
            shelvesError = error.localizedDescription
        }
    }

    /// One page of a category, continuing from `cursor`.
    func categoryPage(_ slug: String, cursor: String?) async throws -> (items: [CatalogItem], next: String?) {
        var p: [String: JSONValue] = ["category": .string(slug), "intent": "all"]
        if let cursor { p["cursor"] = .string(cursor) }
        let r = try await connection.request("plugins.catalog.browse", .object(p), timeout: .seconds(45))
        let items = (r["items"]?.array ?? []).compactMap { Self.parseItem($0, kind: .plugin) }
        for i in items { if let u = i.imageURL { iconsByCatalogId[i.id] = u } }
        return (items, r["nextCursor"]?.string)
    }

    /// One page of ClawHub skills, or search results when `query` is set (search has no paging).
    func skillPage(query: String = "", cursor: String?) async throws -> (items: [CatalogItem], next: String?) {
        var p: [String: JSONValue] = ["kind": "skill", "pageSize": 30]
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { p["query"] = .string(q) } else if let cursor { p["cursor"] = .string(cursor) }
        if let agentId { p["agentId"] = .string(agentId) }
        let r = try await connection.request("catalog.browse", .object(p), timeout: .seconds(45))
        return ((r["items"]?.array ?? []).compactMap { Self.parseItem($0, kind: .skill) }, q.isEmpty ? r["nextCursor"]?.string : nil)
    }

    /// README and release facts for a plugin listing.
    func pluginDetail(_ catalogId: String) async -> (readme: String?, version: String?, repo: URL?) {
        guard let r = try? await connection.request("plugins.catalog.get", ["id": .string(catalogId)], timeout: .seconds(30)) else { return (nil, nil, nil) }
        let d = r["detail"] ?? .null
        return (d["readme"]?.string, d["selectedRelease"]?["version"]?.string, d["repositoryUrl"]?.string.flatMap(URL.init(string:)))
    }

    private func loadServers() async {
        do {
            let snap = try await connection.request("config.get", [:])
            let cfg = snap["sourceConfig"] ?? snap["config"] ?? .null
            let raw = cfg["mcp"]?["servers"]?.object ?? [:]
            var auth: [String: String] = [:]
            if let r = try? await connection.request("mcp.authStatus", [:], timeout: .seconds(15)) {
                for s in r["servers"]?.array ?? [] {
                    if let n = s["serverName"]?.string, let st = s["state"]?.string { auth[n] = st }
                }
            }
            servers = raw.map { name, v in
                MCPServer(name: name, url: v["url"]?.string,
                          command: ([v["command"]?.string] + (v["args"]?.array?.compactMap(\.string) ?? [])).compactMap { $0 }.joined(separator: " ").nilIfEmpty,
                          enabled: v["enabled"]?.bool ?? true, oauth: v["auth"]?.string == "oauth", authState: auth[name])
            }.sorted { $0.name < $1.name }
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func loadPlugins() async {
        guard let r = try? await connection.request("plugins.list", [:]) else { return }
        plugins = (r["plugins"]?.array ?? []).compactMap { p in
            guard let id = p["id"]?.string, p["installed"]?.bool == true else { return nil }
            // Bundled plugins ship with OpenClaw; this list is for what you added.
            guard p["origin"]?.string != "bundled" else { return nil }
            return Plugin(id: id, name: p["name"]?.string ?? id, summary: p["description"]?.string ?? "",
                          version: p["version"]?.string, enabled: p["enabled"]?.bool ?? false,
                          removable: p["removable"]?.bool ?? false, state: p["state"]?.string ?? "",
                          catalogId: p["catalogId"]?.string)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func loadSkills() async {
        var params: [String: JSONValue] = [:]
        if let agentId { params["agentId"] = .string(agentId) }
        guard let r = try? await connection.request("skills.status", .object(params)) else { return }
        skills = (r["skills"]?.array ?? []).compactMap { s in
            guard let key = s["skillKey"]?.string ?? s["name"]?.string else { return nil }
            let installers: [(String, String)] = (s["install"]?.array ?? []).compactMap { i in
                guard let id = i["id"]?.string else { return nil }
                return (id, i["label"]?.string ?? "Install")
            }
            return Skill(
                key: key, name: s["name"]?.string ?? key, summary: s["description"]?.string ?? "",
                emoji: s["emoji"]?.string, homepage: s["homepage"]?.string.flatMap(URL.init(string:)),
                bundled: s["bundled"]?.bool ?? false, eligible: s["eligible"]?.bool ?? false,
                disabled: s["disabled"]?.bool ?? false,
                missingEnv: s["missing"]?["env"]?.array?.compactMap(\.string) ?? [],
                missingBins: (s["missing"]?["bins"]?.array?.compactMap(\.string) ?? []) + (s["missing"]?["anyBins"]?.array?.compactMap(\.string) ?? []),
                primaryEnv: s["primaryEnv"]?.string, installers: installers)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Config writes

    /// Merges a partial config. Objects merge, `null` deletes. Guarded by the current hash so a
    /// concurrent edit on the host isn't overwritten.
    func patchConfig(_ patch: JSONValue, note: String) async throws {
        let snap = try await connection.request("config.get", [:])
        let raw = String(decoding: try JSONEncoder().encode(patch), as: UTF8.self)
        var params: [String: JSONValue] = ["raw": .string(raw), "note": .string(note)]
        if let hash = snap["hash"]?.string { params["baseHash"] = .string(hash) }
        _ = try await connection.request("config.patch", .object(params), timeout: .seconds(90))
    }

    /// Nested object for a key path, e.g. ["plugins","entries","brave","config"] + value.
    static func nest(_ path: [String], _ value: JSONValue) -> JSONValue {
        path.reversed().reduce(value) { inner, key in .object([key: inner]) }
    }

    // MARK: MCP servers

    func addServer(name: String, definition: JSONValue) async throws {
        try await patchConfig(Self.nest(["mcp", "servers", name], definition), note: "Mist: add MCP server \(name)")
        await loadServers()
    }

    func setServer(_ name: String, enabled: Bool) async throws {
        try await patchConfig(Self.nest(["mcp", "servers", name, "enabled"], .bool(enabled)), note: "Mist: \(enabled ? "enable" : "disable") MCP server \(name)")
        await loadServers()
    }

    func removeServer(_ name: String) async throws {
        try await patchConfig(Self.nest(["mcp", "servers", name], .null), note: "Mist: remove MCP server \(name)")
        await loadServers()
    }

    enum SignIn {
        case done
        /// Open `authorizationUrl`. When `capture` is set, the provider redirects to an address
        /// only the gateway host can load, so the app catches that redirect and hands it back.
        case browser(authorizationURL: URL, redirectPrefix: String?, capture: Bool)
    }

    func startSignIn(_ server: String) async throws -> SignIn {
        // A freshly added server can take a moment to reach the runtime config.
        var lastError: Error?
        for attempt in 0..<4 {
            do {
                let r = try await connection.request("mcp.authLogin", ["serverName": .string(server)])
                if r["status"]?.string == "authorized" { return .done }
                guard r["status"]?.string == "redirect", let u = r["authorizationUrl"]?.string.flatMap(URL.init(string:)) else {
                    throw GatewayError(code: "EXPIRED", message: "The sign-in link expired. Try again.", details: nil)
                }
                return .browser(authorizationURL: u, redirectPrefix: r["redirectUrl"]?.string,
                                capture: !(r["usesPublicOrigin"]?.bool ?? false))
            } catch {
                lastError = error
                try? await Task.sleep(for: .milliseconds(700 * (attempt + 1)))
            }
        }
        throw lastError ?? GatewayError(code: "ERROR", message: "Couldn't start sign-in", details: nil)
    }

    func finishSignIn(_ server: String, callbackURL: String) async throws {
        let r = try await connection.request("mcp.authLogin", ["serverName": .string(server), "callbackUrl": .string(callbackURL)])
        guard r["status"]?.string == "authorized" else {
            throw GatewayError(code: "EXPIRED", message: "This sign-in link expired or was already used. Try again.", details: nil)
        }
        await loadServers()
    }

    func refreshAuth() async { await loadServers() }

    // MARK: Skills

    func saveSkillEnv(_ key: String, env: [String: String]) async throws {
        let clean = env.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty }
        _ = try await connection.request("skills.update", ["skillKey": .string(key), "env": .object(clean.mapValues { .string($0) })])
        await loadSkills()
    }

    func setSkill(_ key: String, enabled: Bool) async throws {
        _ = try await connection.request("skills.update", ["skillKey": .string(key), "enabled": .bool(enabled)])
        await loadSkills()
    }

    func runSkillInstaller(skill: String, installId: String) async throws {
        var p: [String: JSONValue] = ["name": .string(skill), "installId": .string(installId), "timeoutMs": 300_000]
        if let agentId { p["agentId"] = .string(agentId) }
        _ = try await connection.request("skills.install", .object(p), timeout: .seconds(320))
        await loadSkills()
    }

    func installSkill(ref: String) async throws {
        var p: [String: JSONValue] = ["source": "clawhub", "slug": .string(ref), "timeoutMs": 180_000]
        if let agentId { p["agentId"] = .string(agentId) }
        _ = try await connection.request("skills.install", .object(p), timeout: .seconds(200))
        await loadSkills()
    }

    func skill(named name: String) -> Skill? { skills.first { $0.key == name || $0.name == name } }

    // MARK: Plugins

    /// Installs a plugin. If the gateway asks for a capability or policy review first, the
    /// returned review describes it and retries with the acknowledgment.
    func installPlugin(_ request: JSONValue, name: String, acknowledge: [String: JSONValue] = [:]) async throws -> InstallReview? {
        var params = request.object ?? [:]
        for (k, v) in acknowledge { params[k] = v }
        do {
            _ = try await connection.request("plugins.install", .object(params), timeout: .seconds(300))
            await loadPlugins()
            return nil
        } catch let e as GatewayError {
            if let token = Self.find("reviewToken", in: e.details) {
                return InstallReview(
                    title: "Allow \(name)?",
                    message: "\(e.message)\n\nThe plugin will run on your gateway with the capabilities it declares.") { [weak self] in
                    _ = try await self?.installPlugin(request, name: name, acknowledge: acknowledge.merging(["acknowledgeCapabilities": ["reviewToken": .string(token)]]) { $1 })
                }
            }
            if Self.find("installPolicyCode", in: e.details) == "install_policy_warning_acknowledgement_required" {
                let reason = Self.find("reason", in: e.details) ?? e.message
                return InstallReview(title: "Install \(name) anyway?", message: reason) { [weak self] in
                    _ = try await self?.installPlugin(request, name: name, acknowledge: acknowledge.merging(["acknowledgeInstallPolicyWarning": true]) { $1 })
                }
            }
            throw e
        }
    }

    func setPlugin(_ id: String, enabled: Bool) async throws {
        _ = try await connection.request("plugins.setEnabled", ["pluginId": .string(id), "enabled": .bool(enabled)], timeout: .seconds(120))
        await loadPlugins()
    }

    func uninstallPlugin(_ id: String) async throws {
        _ = try await connection.request("plugins.uninstall", ["pluginId": .string(id)], timeout: .seconds(120))
        await loadPlugins()
    }

    private static func find(_ key: String, in v: JSONValue?) -> String? {
        guard let v else { return nil }
        switch v {
        case .object(let o):
            if let s = o[key]?.string { return s }
            for (_, child) in o { if let s = find(key, in: child) { return s } }
        case .array(let a):
            for child in a { if let s = find(key, in: child) { return s } }
        default: break
        }
        return nil
    }

    // MARK: ClawHub

    func browse(kind: CatalogItem.Kind, query: String) async throws -> [CatalogItem] {
        var p: [String: JSONValue] = ["kind": .string(kind.rawValue), "pageSize": 40]
        let q = query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { p["query"] = .string(q) }
        if kind == .skill, let agentId { p["agentId"] = .string(agentId) }
        let r = try await connection.request("catalog.browse", .object(p), timeout: .seconds(45))
        if let err = r["remoteError"]?.string ?? r["remoteError"]?["message"]?.string, (r["items"]?.array ?? []).isEmpty {
            throw GatewayError(code: "REMOTE", message: err, details: nil)
        }
        return (r["items"]?.array ?? []).compactMap { Self.parseItem($0, kind: kind) }
    }

    static func parseItem(_ i: JSONValue, kind: CatalogItem.Kind) -> CatalogItem? {
        guard let id = i["id"]?.string else { return nil }
        let c = i["catalog"] ?? .null
        let l = i["local"] ?? .null
        var install: JSONValue?
        if kind == .plugin {
            if let local = l["install"], local["source"]?.string != nil {
                install = local
            } else if let pkg = c["packageName"]?.string {
                var o: [String: JSONValue] = ["source": "clawhub", "packageName": .string(pkg)]
                if let v = c["latestVersion"]?.string { o["version"] = .string(v) }
                install = .object(o)
            }
        }
        return CatalogItem(
            id: id, kind: kind, name: c["name"]?.string ?? c["displayName"]?.string ?? id,
            summary: c["summary"]?.string ?? "", author: c["author"]?.string ?? i["ownerHandle"]?.string,
            official: c["official"]?.bool ?? false, installs: c["installs"]?.int ?? c["downloads"]?.int,
            installed: l["installed"]?.bool ?? false, pluginInstall: install,
            pluginId: l["pluginId"]?.string, skillRef: i["installRef"]?.string ?? (kind == .skill ? id : nil),
            imageURL: c["imageUrl"]?.string.flatMap(URL.init(string:)),
            categories: c["categories"]?.array?.compactMap(\.string) ?? [],
            version: c["latestVersion"]?.string)
    }
}

/// One level of a config object, read through `config.schema.lookup`, for building a settings form.
struct ConfigNode: Identifiable, Hashable {
    let key: String
    let path: [String]
    let type: String
    let label: String
    let help: String?
    let sensitive: Bool
    let advanced: Bool
    let hasChildren: Bool
    let options: [String]
    let restart: Bool
    var id: String { path.joined(separator: ".") }

    var isEditableScalar: Bool { ["string", "number", "integer", "boolean"].contains(type) || !options.isEmpty }
}

extension ConnectorStore {
    /// Fields under a config path, plus each field's current value (secrets come back redacted,
    /// so they're reported as set but never shown).
    func configForm(at path: [String]) async throws -> (nodes: [ConfigNode], values: [String: JSONValue]) {
        let r = try await connection.request("config.schema.lookup", ["path": .string(path.joined(separator: "."))])
        let nodes: [ConfigNode] = (r["children"]?.array ?? []).compactMap { c in
            guard let key = c["key"]?.string, key != "*" else { return nil }
            let types = c["type"]?.array?.compactMap(\.string) ?? [c["type"]?.string].compactMap { $0 }
            let type = types.first { $0 != "null" && $0 != "object" } ?? types.first ?? "object"
            let hint = c["hint"] ?? .null
            return ConfigNode(
                key: key, path: path + [key], type: type,
                label: hint["label"]?.string ?? Self.humanize(key), help: hint["help"]?.string,
                sensitive: hint["sensitive"]?.bool ?? false, advanced: hint["advanced"]?.bool ?? false,
                hasChildren: c["hasChildren"]?.bool ?? false,
                options: c["enum"]?.array?.compactMap(\.string) ?? [],
                restart: c["reloadKind"]?.string == "restart")
        }
        let snap = try? await connection.request("config.get", [:])
        var cur: JSONValue? = snap?["sourceConfig"] ?? snap?["config"]
        for k in path { cur = cur?[k] }
        return (nodes, cur?.object ?? [:])
    }

    func saveConfig(at path: [String], values: [String: JSONValue], label: String) async throws {
        guard !values.isEmpty else { return }
        try await patchConfig(Self.nest(path, .object(values)), note: "Mist: update \(label) settings")
    }

    static func humanize(_ key: String) -> String {
        var out = ""
        for ch in key {
            if ch.isUppercase, !out.isEmpty { out.append(" ") }
            out.append(out.isEmpty ? ch.uppercased() : ch.lowercased())
        }
        return out.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "Api ", with: "API ").replacingOccurrences(of: " api ", with: " API ")
            .replacingOccurrences(of: " url", with: " URL").replacingOccurrences(of: " id", with: " ID")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
