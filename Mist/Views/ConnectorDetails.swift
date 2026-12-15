import SwiftUI

// MARK: - MCP server detail

struct ServerDetailView: View {
    let store: ConnectorStore
    let name: String
    @State private var state = ActionState()
    @State private var signIn: SignInTarget?
    @State private var confirmRemove = false
    @Environment(\.dismiss) private var dismiss

    private var server: ConnectorStore.MCPServer? { store.servers.first { $0.name == name } }

    var body: some View {
        List {
            if let s = server {
                Section {
                    HStack(spacing: 14) {
                        ListingIcon(source: ConnectorTemplate.featured.first { $0.serverName == s.name }.map { .template($0) } ?? .monogram(s.name), size: 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name).font(.headline)
                            Text("MCP server").font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    LabeledContent(s.url != nil ? "URL" : "Command") {
                        Text(s.detail).font(.system(.footnote, design: .monospaced)).lineLimit(3).textSelection(.enabled)
                    }
                    if s.oauth {
                        LabeledContent("Account") {
                            Text(authLabel(s.authState)).foregroundStyle(s.authState == "authorized" ? .green : .orange)
                        }
                    }
                }
                if s.oauth {
                    Section {
                        Button(s.authState == "authorized" ? "Sign in again" : "Sign in", systemImage: "person.badge.key") {
                            if store.requireAdmin() { signIn = SignInTarget(server: s.name, displayName: s.name) }
                        }
                    } footer: {
                        Text("The sign-in is stored on the gateway and shared by its agents.")
                    }
                }
                Section {
                    Toggle("Enabled", isOn: Binding(get: { s.enabled }, set: { on in run { try await store.setServer(s.name, enabled: on) } }))
                        .disabled(state.busy)
                    Button("Remove", role: .destructive) { confirmRemove = true }
                        .disabled(state.busy)
                } footer: {
                    if let e = state.error { Text(e).foregroundStyle(Theme.danger) }
                }
            } else {
                Text("This server was removed.").foregroundStyle(Theme.secondaryText)
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.refreshAuth() }
        .sheet(item: $signIn) { t in OAuthSignInView(store: store, target: t) {} }
        .confirmationDialog("Remove \(name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                run { try await store.removeServer(name); dismiss() }
            }
        } message: {
            Text("Agents lose these tools. You can add it again later.")
        }
    }

    private func authLabel(_ s: String?) -> String {
        switch s {
        case "authorized": "Signed in"
        case "pending-authorization": "Waiting for sign-in"
        case "requires-authorization", "unauthenticated": "Not signed in"
        default: "Unknown"
        }
    }

    private func run(_ op: @escaping () async throws -> Void) {
        guard store.requireAdmin() else { return }
        Task {
            state.busy = true; state.error = nil
            do { try await op() } catch { state.error = error.localizedDescription }
            state.busy = false
        }
    }
}

// MARK: - Skill keys

struct SkillSetupView: View {
    let store: ConnectorStore
    let key: String
    @State private var values: [String: String] = [:]
    @State private var state = ActionState()
    @State private var installing: String?
    @State private var saved = false
    @Environment(\.dismiss) private var dismiss

    private var skill: ConnectorStore.Skill? { store.skills.first { $0.key == key } }

    var body: some View {
        ScrollView {
            if let s = skill {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        ListingIcon(source: s.emoji.map { .emoji($0) } ?? .monogram(s.name), size: 56)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.name).font(.title2.bold())
                            Text(s.eligible ? "Ready" : (s.disabled ? "Turned off" : "Needs setup"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(s.eligible ? .green : .orange)
                        }
                    }
                    Text(s.summary).font(.subheadline).foregroundStyle(Theme.secondaryText)

                    ForEach(s.missingEnv, id: \.self) { env in
                        ConnectorFieldInput(field: field(for: env, skill: s), value: Binding(
                            get: { values[env] ?? "" }, set: { values[env] = $0 }))
                    }

                    if !s.missingBins.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Also needs on the host: " + s.missingBins.joined(separator: ", "), systemImage: "terminal")
                                .font(.footnote.weight(.semibold))
                            ForEach(s.installers, id: \.id) { i in
                                Button {
                                    Task { await install(skill: s, installId: i.id) }
                                } label: {
                                    HStack {
                                        if installing == i.id { ProgressView().controlSize(.small) }
                                        Text(i.label)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.glass)
                                .disabled(installing != nil)
                            }
                            if s.installers.isEmpty {
                                Text("Install it on the gateway host, then pull to refresh.").font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                        }
                        .padding(14)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }

                    if let e = state.error { Text(e).font(.footnote).foregroundStyle(Theme.danger) }
                    if saved && s.eligible {
                        Label("\(s.name) is ready. Your agents can use it now.", systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.green)
                    }

                    if !s.missingEnv.isEmpty {
                        Button {
                            Task { await save(s) }
                        } label: {
                            HStack {
                                if state.busy { ProgressView().controlSize(.small) }
                                Text("Save to gateway").font(.headline)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(state.busy || s.missingEnv.allSatisfy { (values[$0] ?? "").isEmpty })
                    }

                    if !s.bundled || s.disabled || s.eligible {
                        Toggle("Enabled", isOn: Binding(get: { !s.disabled }, set: { on in
                            guard store.requireAdmin() else { return }
                            Task { do { try await store.setSkill(s.key, enabled: on) } catch { state.error = error.localizedDescription } }
                        }))
                        .padding(14)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(16)
            }
        }
        .background(Theme.background)
        .navigationTitle(skill?.name ?? key)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.load() }
    }

    private func field(for env: String, skill: ConnectorStore.Skill) -> ConnectorField {
        var steps = ["Saved on the gateway as \(env) for the \(skill.name) skill only."]
        if let host = skill.homepage?.host() { steps.insert("Create or copy it from \(host). The name usually says what it is: \(env).", at: 0) }
        return ConnectorField(
            id: env, label: env, kind: env.uppercased().contains("URL") ? .url : .secret,
            placeholder: env.uppercased().contains("URL") ? "https://…" : "Paste the key",
            howTo: steps, link: skill.homepage, linkTitle: skill.homepage.map { "Open \($0.host() ?? "homepage")" })
    }

    private func save(_ s: ConnectorStore.Skill) async {
        guard store.requireAdmin() else { return }
        state.busy = true; state.error = nil
        do {
            try await store.saveSkillEnv(s.key, env: values)
            values = [:]
            saved = true
        } catch {
            state.error = error.localizedDescription
        }
        state.busy = false
    }

    private func install(skill: ConnectorStore.Skill, installId: String) async {
        guard store.requireAdmin() else { return }
        installing = installId; state.error = nil
        do { try await store.runSkillInstaller(skill: skill.name, installId: installId) } catch { state.error = error.localizedDescription }
        installing = nil
    }
}

// MARK: - Plugins

struct PluginDetailView: View {
    let store: ConnectorStore
    let pluginId: String
    let name: String
    let template: ConnectorTemplate?
    @State private var state = ActionState()
    @State private var confirmRemove = false
    @Environment(\.dismiss) private var dismiss

    private var plugin: ConnectorStore.Plugin? { store.plugins.first { $0.id == pluginId } }

    var body: some View {
        ConfigFormView(store: store, path: ["plugins", "entries", pluginId, "config"], title: name, embedded: true) {
            Section {
                HStack(spacing: 14) {
                    ListingIcon(source: template.map { .template($0) } ?? store.iconURL(catalogId: plugin?.catalogId).map { .remote($0, name) } ?? .monogram(name), size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.headline)
                        Text(["Plugin", plugin?.version.map { "v\($0)" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
                if let p = plugin, !p.summary.isEmpty {
                    Text(p.summary).font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                if let t = template, !t.setupHelp.isEmpty {
                    WhereToFind(steps: t.setupHelp, link: t.setupLink, linkTitle: t.setupLinkTitle, title: "Where to find the key")
                        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                }
            }
        } footer: {
            if let p = plugin {
                Section {
                    Toggle("Enabled", isOn: Binding(get: { p.enabled }, set: { on in run { try await store.setPlugin(p.id, enabled: on) } }))
                        .disabled(state.busy)
                    if p.removable {
                        Button("Uninstall", role: .destructive) { confirmRemove = true }
                            .disabled(state.busy)
                    }
                } footer: {
                    if let e = state.error { Text(e).foregroundStyle(Theme.danger) }
                }
            }
        }
        .confirmationDialog("Uninstall \(name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Uninstall", role: .destructive) { run { try await store.uninstallPlugin(pluginId); dismiss() } }
        }
    }

    private func run(_ op: @escaping () async throws -> Void) {
        guard store.requireAdmin() else { return }
        Task {
            state.busy = true; state.error = nil
            do { try await op() } catch { state.error = error.localizedDescription }
            state.busy = false
        }
    }
}

/// Settings form built from the gateway's config schema. Secrets are write-only: a saved secret
/// shows as "Saved" and is only sent again when you paste a new one.
struct ConfigFormView<Header: View, Footer: View>: View {
    let store: ConnectorStore
    let path: [String]
    let title: String
    var embedded = false
    @ViewBuilder var header: () -> Header
    @ViewBuilder var footer: () -> Footer

    @State private var nodes: [ConfigNode]?
    @State private var current: [String: JSONValue] = [:]
    @State private var edits: [String: String] = [:]
    @State private var bools: [String: Bool] = [:]
    @State private var loadError: String?
    @State private var saving = false
    @State private var saveError: String?
    @State private var savedAt: Date?

    var body: some View {
        List {
            header()
            if let nodes {
                let basic = nodes.filter { !$0.advanced }
                let advanced = nodes.filter(\.advanced)
                if nodes.isEmpty {
                    Section { Text("Nothing to set up. It's ready to use.").foregroundStyle(Theme.secondaryText) }
                } else {
                    Section("Settings") { ForEach(basic) { row($0) } }
                    if !advanced.isEmpty {
                        Section {
                            DisclosureGroup("Advanced") { ForEach(advanced) { row($0) } }
                        }
                    }
                    if hasChanges || savedAt != nil || saveError != nil {
                        Section {
                            Button {
                                Task { await save() }
                            } label: {
                                HStack {
                                    if saving { ProgressView().controlSize(.small) }
                                    Text(hasChanges ? "Save to gateway" : "Saved").frame(maxWidth: .infinity)
                                }
                            }
                            .disabled(!hasChanges || saving)
                        } footer: {
                            if let saveError { Text(saveError).foregroundStyle(Theme.danger) }
                            else if nodes.contains(where: { $0.restart && changedKeys.contains($0.key) }) {
                                Text("Saving restarts the gateway; Mist reconnects on its own.")
                            }
                        }
                    }
                }
            } else if let loadError {
                Section { Text(loadError).foregroundStyle(Theme.danger) }
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
            footer()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    @ViewBuilder private func row(_ n: ConfigNode) -> some View {
        if n.type == "boolean" {
            Toggle(isOn: Binding(get: { bools[n.key] ?? current[n.key]?.bool ?? false }, set: { bools[n.key] = $0 })) {
                label(n)
            }
        } else if !n.options.isEmpty {
            Picker(selection: Binding(get: { edits[n.key] ?? current[n.key]?.string ?? "" }, set: { edits[n.key] = $0 })) {
                Text("Default").tag("")
                ForEach(n.options, id: \.self) { Text($0).tag($0) }
            } label: { label(n) }
        } else if n.isEditableScalar {
            VStack(alignment: .leading, spacing: 6) {
                label(n)
                let saved = current[n.key] != nil && current[n.key] != .null
                HStack {
                    if n.sensitive {
                        SecureField(saved ? "Saved. Paste a new value to replace it." : "Paste here", text: binding(n.key))
                    } else {
                        TextField(saved ? (current[n.key]?.compactDescription ?? "") : placeholder(n), text: binding(n.key))
                            .keyboardType(n.type == "number" || n.type == "integer" ? .decimalPad : .default)
                    }
                    PasteButton(payloadType: String.self) { s in
                        if let v = s.first { edits[n.key] = v.trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                    .labelStyle(.iconOnly).buttonBorderShape(.capsule).controlSize(.mini).tint(Theme.accent)
                }
                .font(.system(.callout, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            .padding(.vertical, 2)
        } else if n.hasChildren {
            NavigationLink(value: ConnectorRoute.config(path: n.path, title: n.label)) { label(n) }
        }
    }

    private func label(_ n: ConfigNode) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(n.label).font(.subheadline.weight(.semibold))
                if n.sensitive {
                    Label("Secret", systemImage: "key.fill").labelStyle(.titleAndIcon)
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.orange)
                }
            }
            if let help = n.help { Text(help).font(.caption).foregroundStyle(Theme.secondaryText) }
        }
    }

    private func placeholder(_ n: ConfigNode) -> String {
        let k = n.key.lowercased()
        if k.contains("url") || k.contains("uri") { return "https://…" }
        if n.type == "number" || n.type == "integer" { return "Number" }
        return "Not set"
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { edits[key] ?? "" }, set: { edits[key] = $0; savedAt = nil; saveError = nil })
    }

    private var changedKeys: Set<String> {
        Set(edits.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty || current[$0.key]?.string != nil && !$0.value.isEmpty }.keys)
            .union(bools.filter { current[$0.key]?.bool != $0.value }.keys)
    }

    private var hasChanges: Bool { !changedKeys.isEmpty }

    private func load() async {
        loadError = nil
        do {
            let r = try await store.configForm(at: path)
            nodes = r.nodes
            current = r.values
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func save() async {
        guard let nodes, store.requireAdmin() else { return }
        var out: [String: JSONValue] = [:]
        for n in nodes {
            if let b = bools[n.key], current[n.key]?.bool != b { out[n.key] = .bool(b) }
            if let raw = edits[n.key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                if n.type == "number" || n.type == "integer", let d = Double(raw) { out[n.key] = .number(d) }
                else { out[n.key] = .string(raw) }
            }
        }
        saving = true; saveError = nil
        do {
            try await store.saveConfig(at: path, values: out, label: title)
            edits = [:]; bools = [:]
            savedAt = .now
            await load()
        } catch {
            saveError = error.localizedDescription
        }
        saving = false
    }
}

extension ConfigFormView where Header == EmptyView, Footer == EmptyView {
    init(store: ConnectorStore, path: [String], title: String) {
        self.init(store: store, path: path, title: title, header: { EmptyView() }, footer: { EmptyView() })
    }
}

// MARK: - Custom MCP server

struct CustomServerView: View {
    let store: ConnectorStore
    @Binding var path: NavigationPath

    enum Mode: String, CaseIterable { case remote = "Server URL", local = "Command on host" }
    enum Auth: String, CaseIterable { case none = "None", bearer = "Bearer token", header = "Custom header", oauth = "Sign in (OAuth)" }

    @State private var mode: Mode = .remote
    @State private var name = ""
    @State private var url = ""
    @State private var transport = "streamable-http"
    @State private var auth: Auth = .none
    @State private var token = ""
    @State private var headerName = ""
    @State private var command = "npx"
    @State private var args = ""
    @State private var env: [EnvRow] = []
    @State private var state = ActionState()
    @State private var signIn: SignInTarget?

    struct EnvRow: Identifiable { let id = UUID(); var key = ""; var value = "" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Connect any Model Context Protocol server. Its tools show up for every agent on the gateway.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                Picker("Type", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)

                ConnectorFieldInput(field: ConnectorField(
                    id: "name", label: "Name", kind: .text, placeholder: "my-server",
                    howTo: ["A short id. Tools appear to agents as name__tool."]), value: $name)

                if mode == .remote { remote } else { local }

                if let e = state.error { Text(e).font(.footnote).foregroundStyle(Theme.danger) }
                Button {
                    Task { await add() }
                } label: {
                    HStack {
                        if state.busy { ProgressView().controlSize(.small) }
                        Text(auth == .oauth && mode == .remote ? "Add and sign in" : "Add server").font(.headline)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .disabled(!valid || state.busy)
            }
            .padding(16)
        }
        .background(Theme.background)
        .navigationTitle("Custom MCP server")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $signIn) { t in OAuthSignInView(store: store, target: t) { path.removeLast() } }
    }

    @ViewBuilder private var remote: some View {
        ConnectorFieldInput(field: ConnectorField(
            id: "url", label: "Server URL", kind: .url, placeholder: "https://example.com/mcp",
            howTo: ["The server's MCP endpoint, usually ending in /mcp (or /sse for older servers). The provider's docs list it under “remote MCP” or “connect a client”.",
                    "It's fetched from the gateway host, so tailnet and LAN addresses work if the host can reach them."]),
            value: $url, error: url.isEmpty ? nil : ConnectorField(id: "url", label: "", kind: .url).validate(url))

        VStack(alignment: .leading, spacing: 10) {
            Picker("Transport", selection: $transport) {
                Text("Streamable HTTP").tag("streamable-http")
                Text("SSE").tag("sse")
            }
            Picker("Authentication", selection: $auth) {
                ForEach(Auth.allCases, id: \.self) { Text($0.rawValue) }
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

        switch auth {
        case .bearer:
            ConnectorFieldInput(field: ConnectorField(
                id: "token", label: "Token", kind: .secret, placeholder: "Paste the token",
                howTo: ["Sent as “Authorization: Bearer <token>”. Usually called an API key or personal access token in the service's settings."]),
                value: $token)
        case .header:
            ConnectorFieldInput(field: ConnectorField(
                id: "header", label: "Header name", kind: .text, placeholder: "X-API-Key",
                howTo: ["The header the server's docs ask for."]), value: $headerName)
            ConnectorFieldInput(field: ConnectorField(id: "value", label: "Header value", kind: .secret, placeholder: "Paste the value"), value: $token)
        case .oauth:
            Text("After adding, you'll sign in to the service in a browser. The account is saved on the gateway.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
        case .none:
            EmptyView()
        }
    }

    @ViewBuilder private var local: some View {
        ConnectorFieldInput(field: ConnectorField(
            id: "command", label: "Command", kind: .text, placeholder: "npx",
            howTo: ["Runs on the gateway host. npx (Node) and uvx (Python) start most published servers without installing them first."]),
            value: $command)
        ConnectorFieldInput(field: ConnectorField(
            id: "args", label: "Arguments", kind: .text, placeholder: "-y\n@scope/server-name",
            howTo: ["One per line, copied from the server's README."]), value: $args)

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Environment variables").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Add", systemImage: "plus") { env.append(EnvRow()) }.font(.caption.weight(.semibold))
            }
            Text("API keys the server reads from its environment. The README lists the names.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            ForEach($env) { $row in
                HStack {
                    TextField("NAME", text: $row.key).font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    SecureField("value", text: $row.value).font(.system(.footnote, design: .monospaced))
                    Button { env.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Theme.danger)
                }
                .padding(10)
                .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var cleanName: String {
        name.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private var valid: Bool {
        guard !cleanName.isEmpty else { return false }
        switch mode {
        case .remote:
            guard ConnectorField(id: "url", label: "", kind: .url).validate(url) == nil else { return false }
            if auth == .bearer { return !token.isEmpty }
            if auth == .header { return !token.isEmpty && !headerName.isEmpty }
            return true
        case .local:
            return !command.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func add() async {
        guard store.requireAdmin() else { return }
        var o: [String: JSONValue] = ["enabled": true]
        switch mode {
        case .remote:
            o["url"] = .string(url.trimmingCharacters(in: .whitespacesAndNewlines))
            o["transport"] = .string(transport)
            switch auth {
            case .bearer: o["headers"] = ["Authorization": .string("Bearer " + token.trimmingCharacters(in: .whitespacesAndNewlines))]
            case .header: o["headers"] = .object([headerName.trimmingCharacters(in: .whitespaces): .string(token.trimmingCharacters(in: .whitespacesAndNewlines))])
            case .oauth: o["auth"] = "oauth"
            case .none: break
            }
        case .local:
            o["command"] = .string(command.trimmingCharacters(in: .whitespaces))
            o["args"] = .array(args.split(whereSeparator: \.isNewline).map { .string($0.trimmingCharacters(in: .whitespaces)) }.filter { $0 != .string("") })
            let e = env.filter { !$0.key.isEmpty }
            if !e.isEmpty { o["env"] = .object(Dictionary(e.map { ($0.key, JSONValue.string($0.value)) }, uniquingKeysWith: { $1 })) }
        }
        state.busy = true; state.error = nil
        defer { state.busy = false }
        do {
            try await store.addServer(name: cleanName, definition: .object(o))
            if mode == .remote && auth == .oauth {
                signIn = SignInTarget(server: cleanName, displayName: cleanName)
            } else {
                path.removeLast()
            }
        } catch {
            state.error = error.localizedDescription
        }
    }
}
