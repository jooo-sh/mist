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
    @State var target: ConnectorsTarget

    @State private var connection: GatewayConnection?
    @State private var store: ConnectorStore?
    @State private var path = NavigationPath()
    @State private var choosingGateway = false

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
            .safeAreaInset(edge: .top, spacing: 0) {
                KitHeader(title: "Connectors", leading: .close) {
                    if model.store.profiles.count > 1 {
                        GlassIconButton(systemName: "server.rack") { choosingGateway = true }
                    }
                }
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ConnectorRoute.self) { route in
                if let store { route.destination(store: store, path: $path) }
            }
        }
        .optionsSheet(isPresented: $choosingGateway, title: "Gateway") {
            ForEach(model.store.profiles) { p in
                KitAction(p.name, systemImage: p.id == target.gatewayID ? "checkmark" : nil) {
                    target = ConnectorsTarget(gatewayID: p.id, agentId: model.characters.characters.first { $0.gatewayID == p.id }?.agentId)
                }
            }
        }
        .appSheet(isPresented: Binding(get: { store?.showAdminPrompt ?? false }, set: { store?.showAdminPrompt = $0 })) {
            if let connection { AdminAccessSheet(connection: connection, gatewayName: profile?.name ?? "the gateway") }
        }
        .task(id: target.gatewayID) { attach() }
        .task(id: connection?.state == .connected) {
            if connection?.state == .connected { await store?.load() }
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
                EmptyState(icon: "bolt.horizontal.circle", title: "Can't reach \(profile?.name ?? "the gateway")", detail: message) {
                    KitPillButton("Try again") { connection?.reconnectNow() }
                }
            case .pairing:
                EmptyState(icon: "lock", title: "Device not approved",
                           detail: "Approve this device on \(profile?.name ?? "the gateway") first.")
            default:
                ProgressView().tint(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}

/// Centered icon, title, detail and an optional action, for empty and error states.
private struct EmptyState<Actions: View>: View {
    let icon: String
    let title: String
    var detail: String?
    @ViewBuilder var actions: () -> Actions

    init(icon: String, title: String, detail: String? = nil, @ViewBuilder actions: @escaping () -> Actions) {
        self.icon = icon
        self.title = title
        self.detail = detail
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(Theme.secondaryText)
                .padding(.bottom, 4)
            Text(title).font(.title3.bold()).foregroundStyle(Theme.text)
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            actions().padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
    }
}

extension EmptyState where Actions == EmptyView {
    init(icon: String, title: String, detail: String? = nil) {
        self.init(icon: icon, title: title, detail: detail, actions: { EmptyView() })
    }
}

// MARK: - Shared pieces

/// Glass search capsule, like the drawer's.
private struct SearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Theme.secondaryText.opacity(0.8)))
                .textFieldStyle(.plain)
                .foregroundStyle(Theme.text)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .glassEffect(.regular, in: .capsule)
    }
}

/// KitPrimaryButton with a spinner while busy.
struct ConnectorPrimaryButton: View {
    let title: String
    var busy = false
    let action: () -> Void

    init(_ title: String, busy: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.busy = busy
        self.action = action
    }

    var body: some View {
        KitPrimaryButton(title, action: action)
            .overlay(alignment: .leading) {
                if busy { ProgressView().tint(Theme.accentText).padding(.leading, 20).allowsHitTesting(false) }
            }
    }
}

/// A card whose first row expands to show more rows, in place of DisclosureGroup.
struct DisclosureCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    @State private var expanded = false

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        KitCard {
            KitRow(title, action: { withAnimation(.snappy) { expanded.toggle() } }) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            if expanded { content() }
        }
    }
}

/// Error text under a card.
struct ConnectorErrorText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(Theme.danger)
            .padding(.horizontal, 6)
            .fixedSize(horizontal: false, vertical: true)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(spacing: 12) {
                    SearchField(prompt: "Search connectors", text: $query)
                    KitSegmented(options: Tab.allCases, selection: $tab) { t in
                        t == .connected && setupCount > 0 ? "\(t.rawValue) · \(setupCount)" : t.rawValue
                    }
                }
                if !query.isEmpty {
                    searchResults
                } else if tab == .available {
                    available
                } else {
                    connected
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
        .refreshable { await store.load(); await store.loadShelves() }
        .task(id: query) { await search() }
        .task { if skills.isEmpty { skills = (try? await store.skillPage(cursor: nil).items) ?? [] } }
    }

    private var setupCount: Int { store.servers.filter(\.needsSignIn).count + store.skillsNeedingKeys.count }

    // MARK: Available

    @ViewBuilder private var available: some View {
        Shelf(title: "Featured") {
            ForEach(featured) { t in
                Button { path.append(store.route(for: .template(t))) } label: {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                            Text(t.tagline).font(.system(size: 13)).foregroundStyle(Theme.secondaryText).lineLimit(2)
                        }
                        Spacer(minLength: 12)
                        ListingIcon(source: .template(t), size: 60)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(KitRowButtonStyle())
            }
        }

        if store.shelves.isEmpty {
            // Registry unavailable or still loading: the curated set still works.
            Shelf(title: "Popular") {
                ForEach(ConnectorTemplate.featured) { t in row(.template(t)) }
                if store.shelvesError == nil { ProgressView().tint(Theme.secondaryText).frame(maxWidth: .infinity).padding(.vertical, 14) }
            }
        }

        ForEach(store.shelves) { shelf in
            let listings = curated(for: shelf.slug).map(Listing.template) + shelf.items.map(Listing.item)
            if !listings.isEmpty {
                Shelf(title: shelf.label, seeAll: { path.append(ConnectorRoute.category(slug: shelf.slug, label: shelf.label)) }) {
                    ForEach(listings.prefix(5)) { row($0) }
                }
            }
        }

        if !skills.isEmpty {
            Shelf(title: "Skills", seeAll: { path.append(ConnectorRoute.skills) }) {
                ForEach(skills.prefix(5)) { row(.item($0)) }
            }
        }

        Shelf(title: "Something else") {
            Button { path.append(ConnectorRoute.custom) } label: {
                HStack(spacing: 12) {
                    ListingIcon(source: .symbol("point.3.connected.trianglepath.dotted", Theme.accent), size: 32)
                    Text("Custom MCP server").foregroundStyle(Theme.text)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(KitRowButtonStyle())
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
            Shelf(title: "Needs setup") {
                ForEach(signIns) { s in
                    ManageRow(icon: serverIcon(s.name), name: s.name, detail: "Sign in") { path.append(ConnectorRoute.server(s.name)) }
                }
                ForEach(keyed) { s in
                    ManageRow(icon: s.emoji.map { .emoji($0) } ?? .monogram(s.name), name: s.name, detail: "Add key") {
                        path.append(ConnectorRoute.skill(s.key))
                    }
                }
            }
        }

        let any = !store.servers.isEmpty || !store.plugins.isEmpty || !store.addedSkills.isEmpty
        // Skip the card while nothing has loaded, so an empty card doesn't flash.
        if any || store.loadedOnce {
        Shelf(title: !signIns.isEmpty || !keyed.isEmpty ? "Connected" : nil) {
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
                Text("Nothing connected yet").foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 14).padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        }
    }

    private func serverIcon(_ name: String) -> ListingIcon.Source {
        ConnectorTemplate.featured.first { $0.serverName == name }.map { .template($0) } ?? .monogram(name)
    }

    // MARK: Search

    @ViewBuilder private var searchResults: some View {
        Shelf(title: "Results") {
            ForEach(results) { row($0) }
            if searching && results.isEmpty { ProgressView().tint(Theme.secondaryText).frame(maxWidth: .infinity).padding(.vertical, 14) }
            if !searching && results.isEmpty {
                Text("No results for “\(query)”").foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 14).padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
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

/// A shelf: its header (with an optional See all) above a card of rows.
private struct Shelf<Content: View>: View {
    var title: String?
    var seeAll: (() -> Void)?
    @ViewBuilder var content: () -> Content

    init(title: String?, seeAll: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.seeAll = seeAll
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { ShelfHeader(title: title, seeAll: seeAll) }
            KitCard(content: content)
        }
    }
}

private struct ShelfHeader: View {
    let title: String
    var seeAll: (() -> Void)?

    var body: some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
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
        .padding(.horizontal, 6)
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
                Text(listing.name).lineLimit(1).foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                Text(installed ? "View" : "Connect")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(KitRowButtonStyle())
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
                Text(name).lineLimit(1).foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(detail == "Off" ? Theme.secondaryText : Theme.accent)
                }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(KitRowButtonStyle())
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
struct AdminAccessSheet: View {
    let connection: GatewayConnection
    let gatewayName: String
    private var dismiss = SheetDismiss()
    @State private var requestId: String?
    @State private var working = false
    @State private var error: String?

    /// What needs admin access, in a sentence or two. Defaults to the Connectors wording.
    let reason: String?

    init(connection: GatewayConnection, gatewayName: String, reason: String? = nil) {
        self.connection = connection
        self.gatewayName = gatewayName
        self.reason = reason
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "lock.shield.fill").font(.system(size: 34)).foregroundStyle(Theme.accent)
            Text("Allow installs from Mist").font(.title2.bold()).foregroundStyle(Theme.text)
            Text(reason ?? "Connecting things changes \(gatewayName), so Mist needs admin access. You approve it once on the gateway host.")
                .foregroundStyle(Theme.secondaryText)

            if let requestId {
                CommandBox(text: "openclaw devices approve \(requestId)")
                HStack {
                    if working { ProgressView().controlSize(.small).tint(Theme.secondaryText) }
                    Text(working ? "Waiting for approval" : "Approved already?").foregroundStyle(Theme.secondaryText)
                    Spacer()
                    KitPillButton("Check again") { connection.retryWithAdmin() }
                }
                .font(.subheadline)
            }
            if connection.adminProbeFailed {
                Text("Not approved yet.").font(.subheadline).foregroundStyle(.orange)
            }
            if let error { Text(error).font(.subheadline).foregroundStyle(Theme.danger) }
            Spacer(minLength: 0)
            if requestId == nil {
                ConnectorPrimaryButton("Request access", busy: working) {
                    Task { await request() }
                }
                .disabled(working)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background.ignoresSafeArea())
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
            Text(text).font(.system(.footnote, design: .monospaced)).foregroundStyle(Theme.text).textSelection(.enabled)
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
            .textFieldStyle(.plain)
            .foregroundStyle(Theme.text)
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
            Text(field.label).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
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
        // Captured now: the sheet clears `review` as it closes, before Allow's action runs.
        let review = state.wrappedValue.review
        return optionsSheet(isPresented: Binding(
            get: { state.wrappedValue.review != nil }, set: { if !$0 { state.wrappedValue.review = nil } }
        ), title: review?.title, message: review?.message) {
            KitAction("Allow") {
                guard let review else { return }
                Task {
                    state.wrappedValue.busy = true
                    do { try await review.retry(); await then() } catch { state.wrappedValue.error = error.localizedDescription }
                    state.wrappedValue.busy = false
                }
            }
        }
    }

    /// The big Connect button pinned under a detail page.
    func connectBar(_ title: String, busy: Bool, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            ConnectorPrimaryButton(title, busy: busy, action: action)
                .disabled(busy || disabled)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .background {
                    LinearGradient(colors: [Theme.background.opacity(0), Theme.background.opacity(0.9), Theme.background],
                                   startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(false)
                }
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
                    Text(name).font(.title2.bold()).foregroundStyle(Theme.text).lineLimit(2)
                    if official { Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.accent) }
                }
                Text(subtitle).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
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
        KitPage(title: "", leading: .back) {
            VStack(alignment: .leading, spacing: 10) {
                DetailHeader(icon: .template(template), name: template.name,
                             subtitle: [template.kindLabel, template.host].compactMap { $0 }.joined(separator: " · "))
                Text(template.tagline).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if case .plugin = template.install {
                if !template.setupHelp.isEmpty {
                    KitSection("You'll need an API key", footer: "You'll paste it on the next screen, after the plugin installs.") {
                        WhereToFind(steps: template.setupHelp, link: template.setupLink, linkTitle: template.setupLinkTitle)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if template.usesOAuth {
                KitCard {
                    KitRow("You'll sign in to \(template.name) next. The account is saved on your gateway.", icon: "person.badge.key")
                        .font(.subheadline)
                }
            }

            ForEach(template.fields) { f in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(f.label.uppercased())
                        if f.optional { Text("OPTIONAL").foregroundStyle(Theme.secondaryText.opacity(0.7)) }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 6)
                    KitCard {
                        FieldRow(field: f, value: binding(f.id))
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .frame(minHeight: 50)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if let e = errors[f.id] { Text(e).font(.footnote).foregroundStyle(Theme.danger) }
                        WhereToFind(steps: f.howTo, link: f.link, linkTitle: f.linkTitle)
                    }
                    .padding(.horizontal, 6)
                }
            }

            if template.mcpServer(values: [:]) != nil {
                VStack(alignment: .leading, spacing: 8) {
                    DisclosureCard("Advanced") {
                        KitRow("Name") {
                            TextField(template.serverName, text: $name)
                                .textFieldStyle(.plain)
                                .foregroundStyle(Theme.text)
                                .multilineTextAlignment(.trailing)
                                .font(.system(.body, design: .monospaced))
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                    }
                    Group {
                        if store.servers.contains(where: { $0.name == cleanName }) {
                            Text("Replaces the existing server named \(cleanName).").foregroundStyle(.orange)
                        } else if !template.fields.isEmpty {
                            Text("Keys are saved on your gateway, not this phone.").foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .font(.footnote)
                    .padding(.horizontal, 6)
                }
            }

            if let e = state.error { ConnectorErrorText(e) }
        }
        .connectBar(template.usesOAuth ? "Connect with \(template.name)" : "Connect", busy: state.busy) {
            Task { await add() }
        }
        .onAppear {
            if name.isEmpty { name = template.serverName }
            for f in template.fields where values[f.id] == nil { values[f.id] = f.defaultValue }
        }
        .appSheet(item: $signIn) { t in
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
        KitPage(title: "", leading: .back) {
            DetailHeader(icon: Listing.item(item).icon, name: item.name,
                         subtitle: [item.author.map { "by \($0)" }, item.kind == .plugin ? "Plugin" : "Skill"].compactMap { $0 }.joined(separator: " · "),
                         official: item.official)

            KitCard {
                HStack {
                    stat(item.installs.map { $0.formatted(.number.notation(.compactName)) } ?? "–", "Installs")
                    Theme.hairline.frame(width: 1)
                    stat((version ?? item.version).map { "v\($0)" } ?? "–", "Version")
                    Theme.hairline.frame(width: 1)
                    stat(item.official ? "Official" : "Community", "Publisher")
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 12)
            }

            if !item.summary.isEmpty {
                KitSection("About") {
                    Text(item.summary).foregroundStyle(Theme.text)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let readme, !readme.isEmpty {
                KitSection("Details") {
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
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if let repo {
                KitCard {
                    KitRow("Source code", icon: "chevron.left.forwardslash.chevron.right", action: { openURL(repo) }) {
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                    }
                }
            }

            if let e = state.error { ConnectorErrorText(e) }
        }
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
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SearchField(prompt: "Search \(title.lowercased())", text: $query)
                // Lazy, so reaching the last row is what loads the next page.
                LazyVStack(spacing: 0) {
                    let q = query.trimmingCharacters(in: .whitespaces)
                    let templates = curated.map(Listing.template).filter { q.isEmpty || $0.matches(q) }
                    ForEach(Array(templates.enumerated()), id: \.element.id) { i, l in
                        if i > 0 { divider }
                        row(l)
                    }
                    let shown = searchResults ?? items
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, item in
                        if i > 0 || !templates.isEmpty { divider }
                        row(.item(item))
                            .onAppear { if searchResults == nil, item.id == items.last?.id { Task { await loadMore() } } }
                    }
                    if loading {
                        if !templates.isEmpty || !shown.isEmpty { divider }
                        ProgressView().tint(Theme.secondaryText).frame(maxWidth: .infinity).padding(.vertical, 14)
                    }
                    if !loading && templates.isEmpty && shown.isEmpty {
                        Text(error ?? (q.isEmpty ? "Nothing here yet" : "No results")).foregroundStyle(Theme.secondaryText)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.hairline))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) { KitHeader(title: title, leading: .back) }
        .background(Theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { if items.isEmpty { await loadMore() } }
        .task(id: query) { await search() }
    }

    private func row(_ l: Listing) -> some View {
        ListingRow(listing: l, installed: store.isInstalled(l)) { path.append(store.route(for: l)) }
    }

    private var divider: some View { Theme.hairline.frame(height: 1).padding(.leading, 14) }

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
