import Foundation
import SwiftUI

/// One value the user supplies when adding a connector, with directions to where it comes from.
struct ConnectorField: Identifiable, Hashable {
    enum Kind: Hashable { case secret, url, text, path }

    let id: String
    var label: String
    var kind: Kind
    var placeholder: String = ""
    /// Short directions: where to find or create this value.
    var howTo: [String] = []
    /// The page where the value is created, shown as a button.
    var link: URL?
    var linkTitle: String?
    var optional = false
    var defaultValue = ""

    func validate(_ value: String) -> String? {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return optional ? nil : "Required" }
        if kind == .url {
            guard let u = URL(string: v), let scheme = u.scheme, ["http", "https"].contains(scheme), u.host != nil else {
                return "Enter a full URL starting with https://"
            }
        }
        return nil
    }
}

/// A ready-made recipe for adding a capability to OpenClaw from the phone.
struct ConnectorTemplate: Identifiable, Hashable {
    enum Install: Hashable {
        /// Remote MCP server. `{field}` placeholders in the URL and header values are filled in.
        case remoteMCP(url: String, transport: String = "streamable-http", headers: [String: String] = [:], oauth: Bool = false)
        /// Local MCP server started on the gateway host.
        case stdioMCP(command: String, args: [String], env: [String: String] = [:])
        /// Plugin from the official catalog; its own settings form opens after install.
        case plugin(pluginId: String)
    }

    let id: String
    var name: String
    var tagline: String
    var symbol: String
    var tint: Color
    var category: String
    var install: Install
    var fields: [ConnectorField] = []
    var docs: URL?
    /// Plugin templates: directions shown above the plugin's own settings form.
    var setupHelp: [String] = []
    var setupLink: URL?
    var setupLinkTitle: String?
    /// Bundled logo in `ConnectorIcons/`, or nil to draw `symbol`.
    var asset: String? { ["github", "notion", "linear", "sentry", "home-assistant", "context7", "huggingface", "stripe", "brave"].contains(id) ? "ConnectorIcons/\(id)" : nil }
    /// ClawHub category shelf this appears at the top of.
    var shelf: String {
        switch id {
        case "github", "sentry", "context7", "huggingface": "developer-tools"
        case "notion", "linear": "productivity"
        case "stripe": "finance-payments"
        case "brave": "research"
        case "files": "documents-files"
        default: "integrations"
        }
    }
    var host: String? {
        switch install {
        case .remoteMCP(let url, _, _, _): URL(string: url)?.host()
        default: docs?.host()
        }
    }
    static let featuredIDs = ["github", "notion", "linear"]

    /// Name used under `mcp.servers` (MCP templates only).
    var serverName: String { id }

    var kindLabel: String {
        switch install {
        case .remoteMCP(_, _, _, let oauth): oauth ? "MCP · Sign in" : "MCP server"
        case .stdioMCP: "MCP · Runs on host"
        case .plugin: "Plugin"
        }
    }

    var usesOAuth: Bool { if case .remoteMCP(_, _, _, true) = install { true } else { false } }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// The `mcp.servers.<name>` entry with the user's values filled in.
    func mcpServer(values: [String: String]) -> JSONValue? {
        func fill(_ s: String) -> String {
            var out = s
            for (k, v) in values { out = out.replacingOccurrences(of: "{\(k)}", with: v.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return out
        }
        /// Drops entries whose placeholder was an optional field left empty.
        func filled(_ dict: [String: String]) -> [String: JSONValue] {
            var out: [String: JSONValue] = [:]
            for (k, v) in dict {
                let names = Self.placeholders(in: v)
                if names.contains(where: { (values[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
                out[k] = .string(fill(v))
            }
            return out
        }
        switch install {
        case let .remoteMCP(url, transport, headers, oauth):
            var o: [String: JSONValue] = ["url": .string(fill(url)), "transport": .string(transport), "enabled": true]
            let h = filled(headers)
            if !h.isEmpty { o["headers"] = .object(h) }
            if oauth { o["auth"] = "oauth" }
            return .object(o)
        case let .stdioMCP(command, args, env):
            var o: [String: JSONValue] = ["command": .string(command), "args": .array(args.map { .string(fill($0)) }), "enabled": true]
            let e = filled(env)
            if !e.isEmpty { o["env"] = .object(e) }
            return .object(o)
        case .plugin:
            return nil
        }
    }

    static func placeholders(in s: String) -> [String] {
        var out: [String] = []
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            out.append(String(rest[rest.index(after: open)..<close]))
            rest = rest[rest.index(after: close)...]
        }
        return out
    }
}

extension ConnectorTemplate {
    /// Curated quick adds. Everything else comes from ClawHub or a custom MCP server.
    static let featured: [ConnectorTemplate] = [
        ConnectorTemplate(
            id: "github", name: "GitHub", tagline: "Repos, issues, pull requests and Actions",
            symbol: "chevron.left.forwardslash.chevron.right", tint: Color(hex: 0xC9D1D9), category: "Developer",
            install: .remoteMCP(url: "https://api.githubcopilot.com/mcp/", headers: ["Authorization": "Bearer {token}"]),
            fields: [ConnectorField(
                id: "token", label: "Personal access token", kind: .secret, placeholder: "github_pat_…",
                howTo: ["Open GitHub → Settings → Developer settings → Personal access tokens → Fine-grained tokens.",
                        "Generate a new token, choose the repositories, and grant the permissions you want the agent to have (for example Contents, Issues and Pull requests).",
                        "Copy the token. GitHub shows it only once."],
                link: URL(string: "https://github.com/settings/personal-access-tokens/new"), linkTitle: "Create a token on GitHub")],
            docs: URL(string: "https://github.com/github/github-mcp-server")),

        ConnectorTemplate(
            id: "notion", name: "Notion", tagline: "Search, read and update pages and databases",
            symbol: "doc.text", tint: .white, category: "Productivity",
            install: .remoteMCP(url: "https://mcp.notion.com/mcp", oauth: true),
            docs: URL(string: "https://developers.notion.com/docs/mcp")),

        ConnectorTemplate(
            id: "linear", name: "Linear", tagline: "Issues, projects and cycles",
            symbol: "checklist", tint: Color(hex: 0x8B93FF), category: "Productivity",
            install: .remoteMCP(url: "https://mcp.linear.app/mcp", oauth: true),
            docs: URL(string: "https://linear.app/docs/mcp")),

        ConnectorTemplate(
            id: "sentry", name: "Sentry", tagline: "Errors, issues and releases",
            symbol: "exclamationmark.triangle", tint: Color(hex: 0xB57BFF), category: "Developer",
            install: .remoteMCP(url: "https://mcp.sentry.dev/mcp", oauth: true),
            docs: URL(string: "https://docs.sentry.io/product/sentry-mcp/")),

        ConnectorTemplate(
            id: "home-assistant", name: "Home Assistant", tagline: "Control lights, sensors and automations",
            symbol: "house", tint: Color(hex: 0x41BDF5), category: "Home",
            install: .remoteMCP(url: "{url}/api/mcp", headers: ["Authorization": "Bearer {token}"]),
            fields: [
                ConnectorField(
                    id: "url", label: "Home Assistant URL", kind: .url, placeholder: "http://homeassistant.local:8123",
                    howTo: ["The address you open Home Assistant at, without a trailing slash. It has to be reachable from the gateway host, not just from this phone.",
                            "In Home Assistant, add the Model Context Protocol Server integration (Settings → Devices & services → Add integration)."]),
                ConnectorField(
                    id: "token", label: "Long-lived access token", kind: .secret, placeholder: "eyJhbGciOi…",
                    howTo: ["In Home Assistant, open your profile (bottom left) → Security.",
                            "Under Long-lived access tokens, choose Create token, name it “OpenClaw”, and copy it."]),
            ],
            docs: URL(string: "https://www.home-assistant.io/integrations/mcp_server/")),

        ConnectorTemplate(
            id: "context7", name: "Context7", tagline: "Up-to-date library docs for coding questions",
            symbol: "books.vertical", tint: Color(hex: 0x34D399), category: "Developer",
            install: .remoteMCP(url: "https://mcp.context7.com/mcp", headers: ["CONTEXT7_API_KEY": "{key}"]),
            fields: [ConnectorField(
                id: "key", label: "API key", kind: .secret, placeholder: "ctx7sk-…",
                howTo: ["Optional. Works without a key at lower rate limits.",
                        "Sign in at context7.com and create a key on the dashboard."],
                link: URL(string: "https://context7.com/dashboard"), linkTitle: "Open the Context7 dashboard", optional: true)],
            docs: URL(string: "https://github.com/upstash/context7")),

        ConnectorTemplate(
            id: "huggingface", name: "Hugging Face", tagline: "Search models, datasets, Spaces and papers",
            symbol: "face.smiling", tint: Color(hex: 0xFFD21E), category: "AI",
            install: .remoteMCP(url: "https://huggingface.co/mcp", headers: ["Authorization": "Bearer {token}"]),
            fields: [ConnectorField(
                id: "token", label: "Access token", kind: .secret, placeholder: "hf_…",
                howTo: ["On huggingface.co open Settings → Access Tokens → Create new token.",
                        "A Read token is enough."],
                link: URL(string: "https://huggingface.co/settings/tokens"), linkTitle: "Create a token on Hugging Face")],
            docs: URL(string: "https://huggingface.co/settings/mcp")),

        ConnectorTemplate(
            id: "stripe", name: "Stripe", tagline: "Customers, payments, invoices and balances",
            symbol: "creditcard", tint: Color(hex: 0x635BFF), category: "Business",
            install: .remoteMCP(url: "https://mcp.stripe.com", headers: ["Authorization": "Bearer {key}"]),
            fields: [ConnectorField(
                id: "key", label: "Restricted API key", kind: .secret, placeholder: "rk_live_…",
                howTo: ["In the Stripe Dashboard open Developers → API keys → Create restricted key.",
                        "Grant only what the agent needs, and use a test-mode key (rk_test_…) while you try it out."],
                link: URL(string: "https://dashboard.stripe.com/apikeys"), linkTitle: "Open Stripe API keys")],
            docs: URL(string: "https://docs.stripe.com/mcp")),

        ConnectorTemplate(
            id: "brave", name: "Brave Search", tagline: "Private web search for your agents",
            symbol: "magnifyingglass", tint: Color(hex: 0xFB542B), category: "Search",
            install: .plugin(pluginId: "brave"),
            docs: URL(string: "https://brave.com/search/api/"),
            setupHelp: ["Sign up for the Brave Search API and pick a plan (the free tier works).",
                        "Open API Keys in the dashboard, copy the key, and paste it into the API key field below."],
            setupLink: URL(string: "https://api-dashboard.search.brave.com/app/keys"), setupLinkTitle: "Get a Brave Search API key"),

        ConnectorTemplate(
            id: "files", name: "Files on host", tagline: "Read and write files in one folder on the gateway",
            symbol: "folder", tint: Color(hex: 0xF5B94A), category: "System",
            install: .stdioMCP(command: "npx", args: ["-y", "@modelcontextprotocol/server-filesystem", "{path}"]),
            fields: [ConnectorField(
                id: "path", label: "Folder on the gateway host", kind: .path, placeholder: "/home/you/notes",
                howTo: ["An absolute path on the machine running OpenClaw. The agent can only reach files inside it.",
                        "Needs Node.js (npx) on the host."])],
            docs: URL(string: "https://github.com/modelcontextprotocol/servers/tree/main/src/filesystem")),
    ]
}
