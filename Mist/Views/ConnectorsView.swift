import MarkdownUI
import SwiftUI

struct ConnectorsTarget: Identifiable {
    let gatewayID: UUID
    var agentId: String?
    var id: UUID { gatewayID }
}

/// A marketplace for adding capabilities to an OpenClaw gateway: curated connectors, ClawHub
/// plugins by category, ClawHub skills, and what's already connected.
struct ConnectorsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var target: ConnectorsTarget

    @State private var connection: GatewayConnection?
    @State private var store: ConnectorStore?
    @State private var path = NavigationPath()

    private var profile: GatewayProfile? { model.store.profiles.first { $0.id == target.gatewayID } }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let store, store.isConnected {
                    ConnectorsHome(store: store, path: $path)
                } else {
                    connecting
                }
            }
            .navigationTitle("Connectors")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                if model.store.profiles.count > 1 {
                    ToolbarItem(placement: .topBarLeading) { gatewayMenu }
                }
            }
            .navigationDestination(for: ConnectorRoute.self) { route in
                if let store { route.destination(store: store, path: $path) }
            }
        }
        .sheet(isPresented: Binding(get: { store?.showAdminPrompt ?? false }, set: { store?.showAdminPrompt = $0 })) {
            if let connection { AdminAccessSheet(connection: connection, gatewayName: profile?.name ?? "the gateway") }
        }
        .task(id: target.gatewayID) { attach() }
        .task(id: connection?.state == .connected) {
            if connection?.state == .connected { await store?.load() }
        }
    }

    private var gatewayMenu: some View {
        Menu {
            ForEach(model.store.profiles) { p in
                Button {
                    target = ConnectorsTarget(gatewayID: p.id, agentId: model.characters.characters.first { $0.gatewayID == p.id }?.agentId)
                } label: {
                    if p.id == target.gatewayID { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                }
            }
        } label: {
            Image(systemName: "server.rack")
        }
    }

    private func attach() {
        path = NavigationPath()
        guard let conn = model.startConnection(to: target.gatewayID) else { return }
        connection = conn
        store = ConnectorStore(connection: conn, agentId: target.agentId)
    }

    @ViewBuilder private var connecting: some View {
        VStack(spacing: 14) {
            switch connection?.state ?? .idle {
            case .failed(let message):
                ContentUnavailableView {
                    Label("Can't reach \(profile?.name ?? "the gateway")", systemImage: "bolt.horizontal.circle")
                } description: { Text(message) } actions: {
                    Button("Try again") { connection?.reconnectNow() }.buttonStyle(.glass)
                }
            case .pairing:
                ContentUnavailableView("Device not approved", systemImage: "lock",
                                       description: Text("Approve this device on \(profile?.name ?? "the gateway") first."))
            default:
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}

// MARK: - Routes

enum ConnectorRoute: Hashable {
    case template(ConnectorTemplate)
    case listing(ConnectorStore.CatalogItem)
    case category(slug: String, label: String)
    case skills
    case server(String)
    case skill(String)
    case plugin(id: String, name: String, templateID: String?)
    case config(path: [String], title: String)
    case custom

    @MainActor @ViewBuilder
    func destination(store: ConnectorStore, path: Binding<NavigationPath>) -> some View {
        switch self {
        case .template(let t): TemplateSetupView(store: store, template: t, path: path)
        case .listing(let item): ListingDetailView(store: store, item: item, path: path)
        case let .category(slug, label): CategoryListView(store: store, mode: .plugins(slug: slug, label: label), path: path)
        case .skills: CategoryListView(store: store, mode: .skills, path: path)
        case .server(let name): ServerDetailView(store: store, name: name)
        case .skill(let key): SkillSetupView(store: store, key: key)
        case let .plugin(id, name, templateID):
            PluginDetailView(store: store, pluginId: id, name: name,
                             template: ConnectorTemplate.featured.first { $0.id == templateID })
        case let .config(p, title): ConfigFormView(store: store, path: p, title: title)
        case .custom: CustomServerView(store: store, path: path)
        }
    }
}

/// A row in the marketplace: a curated template or a ClawHub listing.
enum Listing: Identifiable, Hashable {
    case template(ConnectorTemplate)
    case item(ConnectorStore.CatalogItem)

    var id: String {
        switch self {
        case .template(let t): "t:" + t.id
        case .item(let i): i.kind.rawValue + ":" + i.id
        }
    }

    var name: String {
        switch self {
        case .template(let t): t.name
        case .item(let i): i.name
        }
    }

    var icon: ListingIcon.Source {
        switch self {
        case .template(let t): .template(t)
        case .item(let i): i.imageURL.map { .remote($0, i.name) } ?? .monogram(i.name)
        }
    }

    func matches(_ q: String) -> Bool {
        switch self {
        case .template(let t): t.name.localizedCaseInsensitiveContains(q) || t.tagline.localizedCaseInsensitiveContains(q)
        case .item(let i): i.name.localizedCaseInsensitiveContains(q) || i.summary.localizedCaseInsensitiveContains(q)
        }
    }
}

extension ConnectorStore {
    func isInstalled(_ item: CatalogItem) -> Bool {
        if item.installed { return true }
        switch item.kind {
        case .plugin: return plugins.contains { $0.catalogId == item.id || (item.pluginId != nil && $0.id == item.pluginId) }
        case .skill: return addedSkills.contains { $0.key == item.slug }
        }
    }

    func isInstalled(_ l: Listing) -> Bool {
        switch l {
        case .template(let t): isInstalled(t)
        case .item(let i): isInstalled(i)
        }
    }

    /// Where tapping a listing goes: its connect page, or its settings once installed.
    func route(for l: Listing) -> ConnectorRoute {
        switch l {
        case .template(let t):
            guard isInstalled(t) else { return .template(t) }
            if case .plugin(let id) = t.install { return .plugin(id: id, name: t.name, templateID: t.id) }
            return .server(t.serverName)
        case .item(let i):
            guard isInstalled(i) else { return .listing(i) }
            switch i.kind {
            case .plugin:
                let id = plugins.first { $0.catalogId == i.id }?.id ?? i.pluginId ?? i.id
                return .plugin(id: id, name: i.name, templateID: nil)
            case .skill:
                return .skill(i.slug)
            }
        }
    }
}

extension ConnectorStore.CatalogItem {
    /// Skill key on the gateway: the last part of `@publisher/slug`.
    var slug: String { skillRef?.split(separator: "/").last.map(String.init) ?? name }
}

// MARK: - Home

private struct ConnectorsHome: View {
    let store: ConnectorStore
    @Binding var path: NavigationPath

    enum Tab: String, CaseIterable { case available = "Available", connected = "Connected" }
    @State private var tab: Tab = .available
    @State private var query = ""
    @State private var results: [Listing] = []
    @State private var searching = false
    @State private var skills: [ConnectorStore.CatalogItem] = []

    private var featured: [ConnectorTemplate] {
        ConnectorTemplate.featuredIDs.compactMap { id in ConnectorTemplate.featured.first { $0.id == id } }
    }

    var body: some View {
        List {
            Section {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { t in
                        Text(t == .connected && setupCount > 0 ? "\(t.rawValue) · \(setupCount)" : t.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if !query.isEmpty {
                searchResults
            } else if tab == .available {
                available
            } else {
                connected
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search connectors")
        .refreshable { await store.load(); await store.loadShelves() }
        .task(id: query) { await search() }
        .task { if skills.isEmpty { skills = (try? await store.skillPage(cursor: nil).items) ?? [] } }
    }

    private var setupCount: Int { store.servers.filter(\.needsSignIn).count + store.skillsNeedingKeys.count }

    // MARK: Available

    @ViewBuilder private var available: some View {
        Section {
            ForEach(featured) { t in
                Button { path.append(store.route(for: .template(t))) } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.name).font(.system(size: 16, weight: .semibold))
                            Text(t.tagline).font(.system(size: 13)).foregroundStyle(Theme.secondaryText).lineLimit(2)
                        }
                        Spacer(minLength: 12)
                        ListingIcon(source: .template(t), size: 60)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Theme.card)
            }
        } header: {
            ShelfHeader(title: "Featured")
        }

        if store.shelves.isEmpty {
            // Registry unavailable or still loading: the curated set still works.
            Section {
                ForEach(ConnectorTemplate.featured) { t in row(.template(t)) }
                if store.shelvesError == nil { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
            } header: {
                ShelfHeader(title: "Popular")
            }
        }

        ForEach(store.shelves) { shelf in
            let listings = curated(for: shelf.slug).map(Listing.template) + shelf.items.map(Listing.item)
            Section {
                ForEach(listings.prefix(5)) { row($0) }
            } header: {
                ShelfHeader(title: shelf.label) { path.append(ConnectorRoute.category(slug: shelf.slug, label: shelf.label)) }
            }
        }

        if !skills.isEmpty {
            Section {
                ForEach(skills.prefix(5)) { row(.item($0)) }
            } header: {
                ShelfHeader(title: "Skills") { path.append(ConnectorRoute.skills) }
            }
        }

        Section {
            Button { path.append(ConnectorRoute.custom) } label: {
                HStack(spacing: 12) {
                    ListingIcon(source: .symbol("point.3.connected.trianglepath.dotted", Theme.accent), size: 32)
                    Text("Custom MCP server")
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(Theme.card)
        } header: {
            ShelfHeader(title: "Something else")
        }
    }

    private func curated(for slug: String) -> [ConnectorTemplate] {
        ConnectorTemplate.featured.filter { $0.shelf == slug && !ConnectorTemplate.featuredIDs.contains($0.id) }
    }

    private func row(_ l: Listing) -> some View {
        ListingRow(listing: l, installed: store.isInstalled(l)) { path.append(store.route(for: l)) }
    }

    // MARK: Connected

    @ViewBuilder private var connected: some View {
        let signIns = store.servers.filter(\.needsSignIn)
        let keyed = store.skillsNeedingKeys
        if !signIns.isEmpty || !keyed.isEmpty {
            Section {
                ForEach(signIns) { s in
                    ManageRow(icon: serverIcon(s.name), name: s.name, detail: "Sign in") { path.append(ConnectorRoute.server(s.name)) }
                }
                ForEach(keyed) { s in
                    ManageRow(icon: s.emoji.map { .emoji($0) } ?? .monogram(s.name), name: s.name, detail: "Add key") {
                        path.append(ConnectorRoute.skill(s.key))
                    }
                }
            } header: {
                ShelfHeader(title: "Needs setup")
            }
        }

        let any = !store.servers.isEmpty || !store.plugins.isEmpty || !store.addedSkills.isEmpty
        Section {
            ForEach(store.servers.filter { !$0.needsSignIn }) { s in
                ManageRow(icon: serverIcon(s.name), name: s.name, detail: s.enabled ? nil : "Off") { path.append(ConnectorRoute.server(s.name)) }
            }
            ForEach(store.plugins) { p in
                let t = ConnectorTemplate.featured.first { if case .plugin(p.id) = $0.install { true } else { false } }
                ManageRow(icon: t.map { .template($0) } ?? store.iconURL(catalogId: p.catalogId).map { .remote($0, p.name) } ?? .monogram(p.name),
                          name: p.name, detail: p.enabled ? nil : "Off") {
                    path.append(ConnectorRoute.plugin(id: p.id, name: p.name, templateID: t?.id))
                }
            }
            ForEach(store.addedSkills.filter { !$0.needsKeyOnly }) { s in
                ManageRow(icon: s.emoji.map { .emoji($0) } ?? .monogram(s.name), name: s.name, detail: s.disabled ? "Off" : nil) {
                    path.append(ConnectorRoute.skill(s.key))
                }
            }
            if !any && store.loadedOnce {
                Text("Nothing connected yet").foregroundStyle(Theme.secondaryText).listRowBackground(Theme.card)
            }
        } header: {
            if !signIns.isEmpty || !keyed.isEmpty { ShelfHeader(title: "Connected") }
        }
    }

    private func serverIcon(_ name: String) -> ListingIcon.Source {
        ConnectorTemplate.featured.first { $0.serverName == name }.map { .template($0) } ?? .monogram(name)
    }

    // MARK: Search

    @ViewBuilder private var searchResults: some View {
        Section {
            ForEach(results) { row($0) }
            if searching && results.isEmpty { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
            if !searching && results.isEmpty {
                Text("No results for “\(query)”").foregroundStyle(Theme.secondaryText).listRowBackground(Theme.card)
            }
        } header: {
            ShelfHeader(title: "Results")
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = []; return }
        let local = ConnectorTemplate.featured.map(Listing.template).filter { $0.matches(q) }
        results = local
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        searching = true
        async let p = (try? await store.browse(kind: .plugin, query: q)) ?? []
        async let s = (try? await store.skillPage(query: q, cursor: nil).items) ?? []
        let (plugins, skills) = await (p, s)
        guard !Task.isCancelled else { return }
        results = local + plugins.map(Listing.item) + skills.map(Listing.item)
        searching = false
    }
}

private struct ShelfHeader: View {
    let title: String
    var seeAll: (() -> Void)?

    var body: some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            Spacer()
            if let seeAll {
                Button(action: seeAll) {
                    HStack(spacing: 3) {
                        Text("See all")
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                }
                .buttonStyle(.plain)
            }
        }
        .textCase(nil)
        .padding(.horizontal, -4)
    }
}

struct ListingRow: View {
    let listing: Listing
    let installed: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ListingIcon(source: listing.icon, size: 32)
                Text(listing.name).lineLimit(1)
                Spacer(minLength: 8)
                Text(installed ? "View" : "Connect")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.card)
    }
}

private struct ManageRow: View {
    let icon: ListingIcon.Source
    let name: String
    var detail: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ListingIcon(source: icon, size: 32)
                Text(name).lineLimit(1)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(detail == "Off" ? Theme.secondaryText : Theme.accent)
                }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Theme.card)
    }
}

// MARK: - Icons

/// App-icon style tile: a bundled logo, a ClawHub icon, an emoji, or initials.
struct ListingIcon: View {
    enum Source: Hashable {
        case asset(String)
        case remote(URL, String)
        case emoji(String)
        case symbol(String, Color)
        case monogram(String)

        static func template(_ t: ConnectorTemplate) -> Source {
            t.asset.map { .asset($0) } ?? .symbol(t.symbol, t.tint)
        }
    }

    let source: Source
    var size: CGFloat = 32

    var body: some View {
        tile
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
    }

    @ViewBuilder private var tile: some View {
        switch source {
        case .asset(let name):
            Image(name).resizable().scaledToFill().background(Color.white)
        case let .remote(url, name):
            RemoteIcon(url: url) { Monogram(name: name, size: size) }
        case .emoji(let e):
            Text(e).font(.system(size: size * 0.56))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.17))
        case let .symbol(name, tint):
            Image(systemName: name).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LinearGradient(colors: [tint, tint.opacity(0.65)], startPoint: .top, endPoint: .bottom))
        case .monogram(let name):
            Monogram(name: name, size: size)
        }
    }
}

private struct Monogram: View {
    let name: String
    let size: CGFloat

    private static let colors: [UInt32] = [0x5B6CF9, 0xE5484D, 0x30A46C, 0xF76B15, 0x8E4EC6, 0x0090FF, 0xD6409F, 0x12A594, 0xAD7F58]

    var body: some View {
        let letters = initials
        let hash = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7FFFFFFF }
        Text(letters)
            .font(.system(size: size * (letters.count > 1 ? 0.36 : 0.46), weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: Self.colors[hash % Self.colors.count]))
    }

    private var initials: String {
        let cleaned = name.replacingOccurrences(of: "OpenClaw ", with: "").replacingOccurrences(of: "@", with: "")
        let words = cleaned.split { !$0.isLetter && !$0.isNumber }.filter { !$0.isEmpty }
        if words.count >= 2 { return String(words[0].prefix(1) + words[1].prefix(1)).uppercased() }
        return String(words.first?.prefix(1) ?? "?").uppercased()
    }
}

@MainActor private enum IconCache { static var images: [URL: UIImage] = [:] }

/// Loads an icon once per URL and keeps it in memory for the session.
private struct RemoteIcon<Placeholder: View>: View {
    let url: URL
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().background(Color(white: 0.17))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            if let hit = IconCache.images[url] { image = hit; return }
            guard let (data, _) = try? await URLSession.shared.data(from: url), let img = UIImage(data: data) else { return }
            IconCache.images[url] = img
            image = img
        }
    }
}

// MARK: - Admin access

/// Installing needs `operator.admin`. Files the scope upgrade over the live connection and waits
/// for someone to approve it on the host.
private struct AdminAccessSheet: View {
    let connection: GatewayConnection
    let gatewayName: String
    @Environment(\.dismiss) private var dismiss
    @State private var requestId: String?
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "lock.shield.fill").font(.system(size: 34)).foregroundStyle(Theme.accent)
            Text("Allow installs from Mist").font(.title2.bold())
            Text("Connecting things changes \(gatewayName), so Mist needs admin access. You approve it once on the gateway host.")
                .foregroundStyle(Theme.secondaryText)

            if let requestId {
                CommandBox(text: "openclaw devices approve \(requestId)")
                HStack {
                    if working { ProgressView().controlSize(.small) }
                    Text(working ? "Waiting for approval" : "Approved already?").foregroundStyle(Theme.secondaryText)
                    Spacer()
                    Button("Check again") { connection.retryWithAdmin() }
                }
                .font(.subheadline)
            }
            if connection.adminProbeFailed {
                Text("Not approved yet.").font(.subheadline).foregroundStyle(.orange)
            }
            if let error { Text(error).font(.subheadline).foregroundStyle(Theme.danger) }
            Spacer(minLength: 0)
            if requestId == nil {
                Button {
                    Task { await request() }
                } label: {
                    HStack {
                        if working { ProgressView().controlSize(.small) }
                        Text("Request access").font(.headline)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .disabled(working)
            }
        }
        .padding(24)
        .presentationDetents([.medium])
        .presentationBackground(Theme.background)
        .onChange(of: connection.isAdmin) { _, granted in if granted { dismiss() } }
    }

    private func request() async {
        working = true
        error = nil
        do {
            let id = try await connection.requestAdminAccess()
            requestId = id
            try await connection.waitForAdminApproval(requestId: id)
        } catch {
            // A dropped connection ends the wait; "Check again" still works after approval.
            if requestId == nil { self.error = error.localizedDescription }
        }
        working = false
    }
}

struct CommandBox: View {
    let text: String
    var body: some View {
        HStack {
            Text(text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            Spacer(minLength: 8)
            CopyButton(text: text)
        }
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 6)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Fields

/// Secure or plain input with paste, for one connector value.
struct FieldRow: View {
    let field: ConnectorField
    @Binding var value: String
    var savedSecret = false
    @State private var revealed = false

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if field.kind == .secret && !revealed {
                    SecureField(savedSecret ? "Saved" : field.placeholder, text: $value)
                } else {
                    TextField(savedSecret ? "Saved" : field.placeholder, text: $value, axis: field.kind == .text ? .vertical : .horizontal)
                }
            }
            .font(.system(.body, design: field.kind == .text ? .default : .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(field.kind == .url ? .URL : .default)
            .textContentType(field.kind == .secret ? .password : nil)

            if field.kind == .secret && !value.isEmpty {
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye").foregroundStyle(Theme.secondaryText)
                }
                .buttonStyle(.plain)
            }
            PasteButton(payloadType: String.self) { strings in
                if let s = strings.first { value = s.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .tint(Theme.accent)
            .controlSize(.small)
        }
    }
}

/// Field with its label and directions, for screens that aren't lists.
struct ConnectorFieldInput: View {
    let field: ConnectorField
    @Binding var value: String
    var error: String?
    var savedSecret = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(field.label).font(.subheadline.weight(.semibold))
            FieldRow(field: field, value: $value, savedSecret: savedSecret)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(error != nil ? Theme.danger : Theme.hairline))
            if let error { Text(error).font(.caption).foregroundStyle(Theme.danger) }
            if !field.howTo.isEmpty || field.link != nil {
                WhereToFind(steps: field.howTo, link: field.link, linkTitle: field.linkTitle)
            }
        }
    }
}

/// Short numbered directions and a link to the page where the value is created.
struct WhereToFind: View {
    let steps: [String]
    var link: URL?
    var linkTitle: String?
    var title: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title { Text(title).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText) }
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if steps.count > 1 { Text("\(i + 1).").monospacedDigit() }
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
            }
            if let link {
                Button { openURL(link) } label: {
                    HStack(spacing: 4) {
                        Text(linkTitle ?? link.host() ?? "Open")
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .textCase(nil)
    }
}

/// Shared busy and error state for screens that change the gateway.
struct ActionState {
    var busy = false
    var error: String?
    var review: ConnectorStore.InstallReview?
}

extension View {
    /// Confirmation for installs the gateway wants reviewed, then retries with the acknowledgment.
    func reviewAlert(_ state: Binding<ActionState>, store: ConnectorStore, then: @escaping () async -> Void) -> some View {
        alert(state.wrappedValue.review?.title ?? "", isPresented: Binding(
            get: { state.wrappedValue.review != nil }, set: { if !$0 { state.wrappedValue.review = nil } }
        ), presenting: state.wrappedValue.review) { review in
            Button("Cancel", role: .cancel) {}
            Button("Allow") {
                Task {
                    state.wrappedValue.busy = true
                    do { try await review.retry(); await then() } catch { state.wrappedValue.error = error.localizedDescription }
                    state.wrappedValue.busy = false
                }
            }
        } message: { review in
            Text(review.message)
        }
    }

    /// The big Connect button pinned under a detail page.
    func connectBar(_ title: String, busy: Bool, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom) {
            Button(action: action) {
                HStack {
                    if busy { ProgressView().controlSize(.small) }
                    Text(title).font(.headline)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .buttonStyle(.glassProminent)
            .disabled(busy || disabled)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }
}

private struct DetailHeader: View {
    let icon: ListingIcon.Source
    let name: String
    let subtitle: String
    var official = false

    var body: some View {
        HStack(spacing: 16) {
            ListingIcon(source: icon, size: 72)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(name).font(.title2.bold()).lineLimit(2)
                    if official { Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.accent) }
                }
                Text(subtitle).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
    }
}

// MARK: - Curated connector

private struct TemplateSetupView: View {
    let store: ConnectorStore
    let template: ConnectorTemplate
    @Binding var path: NavigationPath

    @State private var values: [String: String] = [:]
    @State private var name = ""
    @State private var errors: [String: String] = [:]
    @State private var state = ActionState()
    @State private var signIn: SignInTarget?

    var body: some View {
        List {
            Section {
                DetailHeader(icon: .template(template), name: template.name,
                             subtitle: [template.kindLabel, template.host].compactMap { $0 }.joined(separator: " · "))
            } footer: {
                Text(template.tagline).font(.subheadline).foregroundStyle(Theme.secondaryText).padding(.top, 6)
            }

            if case .plugin = template.install {
                if !template.setupHelp.isEmpty {
                    Section {
                        WhereToFind(steps: template.setupHelp, link: template.setupLink, linkTitle: template.setupLinkTitle)
                            .listRowBackground(Theme.card)
                    } header: {
                        Text("You'll need an API key")
                    } footer: {
                        Text("You'll paste it on the next screen, after the plugin installs.")
                    }
                }
            } else if template.usesOAuth {
                Section {
                    Label("You'll sign in to \(template.name) next. The account is saved on your gateway.", systemImage: "person.badge.key")
                        .font(.subheadline)
                        .listRowBackground(Theme.card)
                }
            }

            ForEach(template.fields) { f in
                Section {
                    FieldRow(field: f, value: binding(f.id)).listRowBackground(Theme.card)
                } header: {
                    HStack {
                        Text(f.label)
                        if f.optional { Text("Optional").foregroundStyle(Theme.secondaryText.opacity(0.7)) }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let e = errors[f.id] { Text(e).foregroundStyle(Theme.danger) }
                        WhereToFind(steps: f.howTo, link: f.link, linkTitle: f.linkTitle)
                    }
                }
            }

            if template.mcpServer(values: [:]) != nil {
                Section {
                    DisclosureGroup("Advanced") {
                        LabeledContent("Name") {
                            TextField(template.serverName, text: $name)
                                .multilineTextAlignment(.trailing)
                                .font(.system(.body, design: .monospaced))
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                    }
                    .listRowBackground(Theme.card)
                } footer: {
                    if store.servers.contains(where: { $0.name == cleanName }) {
                        Text("Replaces the existing server named \(cleanName).").foregroundStyle(.orange)
                    } else if !template.fields.isEmpty {
                        Text("Keys are saved on your gateway, not this phone.")
                    }
                }
            }

            if let e = state.error {
                Section { Text(e).foregroundStyle(Theme.danger).listRowBackground(Theme.card) }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .connectBar(template.usesOAuth ? "Connect with \(template.name)" : "Connect", busy: state.busy) {
            Task { await add() }
        }
        .onAppear {
            if name.isEmpty { name = template.serverName }
            for f in template.fields where values[f.id] == nil { values[f.id] = f.defaultValue }
        }
        .sheet(item: $signIn) { t in
            OAuthSignInView(store: store, target: t) { path.removeLast() }
        }
        .reviewAlert($state, store: store) { await afterPluginInstall() }
    }

    private var cleanName: String {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return n.isEmpty ? template.serverName : n
    }

    private func binding(_ id: String) -> Binding<String> {
        Binding(get: { values[id] ?? "" }, set: { values[id] = $0; errors[id] = nil })
    }

    private func add() async {
        state.error = nil
        errors = [:]
        for f in template.fields { if let e = f.validate(values[f.id] ?? "") { errors[f.id] = e } }
        guard errors.isEmpty, store.requireAdmin() else { return }
        state.busy = true
        defer { state.busy = false }
        do {
            switch template.install {
            case .plugin(let id):
                if let review = try await store.installPlugin(["source": "official", "pluginId": .string(id)], name: template.name) {
                    state.review = review
                    return
                }
                await afterPluginInstall()
            default:
                var v = values
                if let u = v["url"] { v["url"] = u.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
                guard let def = template.mcpServer(values: v) else { return }
                try await store.addServer(name: cleanName, definition: def)
                if template.usesOAuth {
                    signIn = SignInTarget(server: cleanName, displayName: template.name)
                } else {
                    path.removeLast()
                    path.append(ConnectorRoute.server(cleanName))
                }
            }
        } catch {
            state.error = error.localizedDescription
        }
    }

    private func afterPluginInstall() async {
        guard case .plugin(let id) = template.install else { return }
        path.removeLast()
        path.append(ConnectorRoute.plugin(id: id, name: template.name, templateID: template.id))
    }
}

// MARK: - ClawHub listing

private struct ListingDetailView: View {
    let store: ConnectorStore
    let item: ConnectorStore.CatalogItem
    @Binding var path: NavigationPath

    @State private var readme: String?
    @State private var version: String?
    @State private var repo: URL?
    @State private var expanded = false
    @State private var state = ActionState()
    @Environment(\.openURL) private var openURL

    private var installed: Bool { store.isInstalled(item) }

    var body: some View {
        List {
            Section {
                DetailHeader(icon: Listing.item(item).icon, name: item.name,
                             subtitle: [item.author.map { "by \($0)" }, item.kind == .plugin ? "Plugin" : "Skill"].compactMap { $0 }.joined(separator: " · "),
                             official: item.official)
            }

            Section {
                HStack {
                    stat(item.installs.map { $0.formatted(.number.notation(.compactName)) } ?? "–", "Installs")
                    Divider()
                    stat((version ?? item.version).map { "v\($0)" } ?? "–", "Version")
                    Divider()
                    stat(item.official ? "Official" : "Community", "Publisher")
                }
                .listRowBackground(Theme.card)
            }

            if !item.summary.isEmpty {
                Section("About") {
                    Text(item.summary).listRowBackground(Theme.card)
                }
            }

            if let readme, !readme.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Markdown(readme)
                            .markdownTheme(Theme.markdown)
                            .frame(maxHeight: expanded ? nil : 220, alignment: .top)
                            .clipped()
                        Button(expanded ? "Less" : "More") { withAnimation { expanded.toggle() } }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .buttonStyle(.plain)
                    }
                    .listRowBackground(Theme.card)
                } header: {
                    Text("Details")
                }
            }

            if let repo {
                Section {
                    Button { openURL(repo) } label: {
                        Label("Source code", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    .listRowBackground(Theme.card)
                }
            }

            if let e = state.error {
                Section { Text(e).foregroundStyle(Theme.danger).listRowBackground(Theme.card) }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .connectBar(installed ? "Open" : "Connect", busy: state.busy, disabled: !installed && item.kind == .plugin && item.pluginInstall == nil) {
            if installed { path.append(store.route(for: .item(item))) } else { Task { await install() } }
        }
        .task {
            guard item.kind == .plugin, readme == nil else { return }
            let d = await store.pluginDetail(item.id)
            readme = d.readme.map(Self.trimReadme)
            version = d.version
            repo = d.repo
        }
        .reviewAlert($state, store: store) { openInstalled() }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(label).font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity)
    }

    /// Drops the README's own title (the header already shows the name) and inline HTML.
    private static func trimReadme(_ s: String) -> String {
        var lines = s.components(separatedBy: .newlines)
        if let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), lines[first].hasPrefix("# ") {
            lines.remove(at: first)
        }
        return lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("<") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func install() async {
        guard store.requireAdmin() else { return }
        state.busy = true; state.error = nil
        defer { state.busy = false }
        do {
            switch item.kind {
            case .plugin:
                guard let req = item.pluginInstall else { return }
                if let review = try await store.installPlugin(req, name: item.name) {
                    state.review = review
                    return
                }
                openInstalled()
            case .skill:
                guard let ref = item.skillRef else { return }
                try await store.installSkill(ref: ref)
                openInstalled()
            }
        } catch {
            state.error = error.localizedDescription
        }
    }

    /// Straight to settings or the key form after installing.
    private func openInstalled() {
        path.removeLast()
        path.append(store.route(for: .item(item)))
    }
}

// MARK: - See all

private struct CategoryListView: View {
    enum Mode: Hashable {
        case plugins(slug: String, label: String)
        case skills
    }

    let store: ConnectorStore
    let mode: Mode
    @Binding var path: NavigationPath

    @State private var items: [ConnectorStore.CatalogItem] = []
    @State private var next: String?
    @State private var exhausted = false
    @State private var loading = false
    @State private var error: String?
    @State private var query = ""
    @State private var searchResults: [ConnectorStore.CatalogItem]?

    private var title: String {
        switch mode {
        case .plugins(_, let label): label
        case .skills: "Skills"
        }
    }

    private var curated: [ConnectorTemplate] {
        guard case .plugins(let slug, _) = mode else { return [] }
        return ConnectorTemplate.featured.filter { $0.shelf == slug }
    }

    var body: some View {
        List {
            Section {
                let q = query.trimmingCharacters(in: .whitespaces)
                let templates = curated.map(Listing.template).filter { q.isEmpty || $0.matches(q) }
                ForEach(templates) { row($0) }
                let shown = searchResults ?? items
                ForEach(shown) { item in
                    row(.item(item))
                        .onAppear { if searchResults == nil, item.id == items.last?.id { Task { await loadMore() } } }
                }
                if loading { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
                if !loading && templates.isEmpty && shown.isEmpty {
                    Text(error ?? (q.isEmpty ? "Nothing here yet" : "No results")).foregroundStyle(Theme.secondaryText)
                        .listRowBackground(Theme.card)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle(title)
        .navigationSubtitle("Connectors")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(title.lowercased())")
        .task { if items.isEmpty { await loadMore() } }
        .task(id: query) { await search() }
    }

    private func row(_ l: Listing) -> some View {
        ListingRow(listing: l, installed: store.isInstalled(l)) { path.append(store.route(for: l)) }
    }

    private func loadMore() async {
        guard !loading, !exhausted else { return }
        loading = true
        defer { loading = false }
        do {
            let page = switch mode {
            case .plugins(let slug, _): try await store.categoryPage(slug, cursor: next)
            case .skills: try await store.skillPage(cursor: next)
            }
            let seen = Set(items.map(\.id))
            items += page.items.filter { !seen.contains($0.id) }
            next = page.next
            exhausted = page.next == nil
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { searchResults = nil; return }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        loading = true
        defer { loading = false }
        switch mode {
        case .plugins(let slug, _):
            let remote = (try? await store.browse(kind: .plugin, query: q)) ?? []
            let local = items.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.summary.localizedCaseInsensitiveContains(q) }
            let ids = Set(local.map(\.id))
            searchResults = local + remote.filter { $0.categories.contains(slug) && !ids.contains($0.id) }
        case .skills:
            searchResults = (try? await store.skillPage(query: q, cursor: nil).items) ?? []
        }
    }
}
