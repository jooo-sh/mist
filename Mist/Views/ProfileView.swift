import SwiftUI

/// A character's profile: their picture fills the screen, then scrolls away into a compact header.
/// Below: details, and the media, components and links from the conversation.
struct ProfileView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let characterID: UUID
    @State private var editing: Character?
    @State private var collapsed = false
    /// Pull-down overscroll. Kept in a class so only the hero re-renders while you pull, not the page.
    @State private var stretch = StretchBox()
    @State private var library = ChatLibrary(messages: [])
    @State private var tab: LibraryTab = .media
    @State private var confirmDelete = false
    @State private var showingMore = false
    @State private var settingUp = false
    @Namespace private var tabPill

    enum LibraryTab: String, CaseIterable { case media = "Media", components = "Components", links = "Links" }

    private var character: Character? { model.characters.character(characterID) }

    var body: some View {
        GeometryReader { geo in
            let heroHeight = max(geo.size.height * 0.66, 440)
            if let c = character {
                let chat = model.chat(for: c)
                let libraryKey = "\(chat?.messages.count ?? 0)-\(chat?.messages.last?.id ?? "")"
                ScrollView {
                    VStack(spacing: 0) {
                        StretchReader(box: stretch) { s in
                            hero(c, chat: chat, width: geo.size.width, height: heroHeight, stretch: s)
                        }
                        details(c, chat: chat)
                            .padding(.horizontal, 16)
                            .padding(.top, 18)
                            .padding(.bottom, 40)
                            // Always enough room to scroll the picture away.
                            .frame(minHeight: geo.size.height, alignment: .top)
                    }
                }
                .scrollIndicators(.hidden)
                .ignoresSafeArea(edges: .top)
                .onScrollGeometryChange(for: Bool.self) {
                    ($0.contentOffset.y + $0.contentInsets.top) > heroHeight - 150
                } action: { _, v in
                    collapsed = v
                }
                .onScrollGeometryChange(for: CGFloat.self) {
                    max(0, -($0.contentOffset.y + $0.contentInsets.top))
                } action: { _, v in
                    if stretch.value != v { stretch.value = v }
                }
                .overlay(alignment: .top) { topBar(c, collapsed: collapsed) }
                .task(id: libraryKey) {
                    // Scanning every message for links and components is slow; do it off the main thread.
                    let messages = chat?.messages ?? []
                    let built = await Task.detached(priority: .userInitiated) { ChatLibrary(messages: messages) }.value
                    if !Task.isCancelled { library = built }
                }
                .environment(\.characterColor, AppSettings.shared.accent(for: c.color))
                .environment(\.sendMessage) { text in
                    Task { await chat?.send(text, attachments: []) }
                    dismiss()
                }
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .optionsSheet(isPresented: $showingMore, title: character?.displayName) {
            if let c = character {
                KitAction("Edit", systemImage: "pencil") { editing = c }
                let muted = model.notifications.isMuted(c.id)
                KitAction(muted ? "Unmute notifications" : "Mute notifications",
                          systemImage: muted ? "bell" : "bell.slash") {
                    model.notifications.toggleMute(for: c.id)
                }
                if let agent = c.agentId {
                    KitAction("Copy agent ID", systemImage: "doc.on.doc") { UIPasteboard.general.string = agent }
                }
                KitAction("Hide \(c.displayName)", systemImage: "eye.slash") {
                    dismiss()
                    model.hide(c)
                }
                KitAction("Delete \(c.displayName)", systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
        }
        .confirm("Delete \(character?.displayName ?? "")?", isPresented: $confirmDelete,
                 message: "Chats stay on the gateway.", action: "Delete") {
            if let c = character { model.delete(c) }
            dismiss()
        }
        .appSheet(item: $editing) { ContactEditor(character: $0).environment(model) }
        .appSheet(isPresented: $settingUp) {
            if let id = character?.gatewayID { MistSetupView(gatewayID: id).environment(model) }
        }
    }

    // MARK: Hero

    private func hero(_ c: Character, chat: GatewayChat?, width: CGFloat, height: CGFloat, stretch: CGFloat) -> some View {
        let state = model.status(of: c)
        let modelName = chat?.mainSession?.modelName
        return ZStack(alignment: .bottomLeading) {
            art(c, chat: chat, size: CGSize(width: width, height: height + stretch))
            // Progressive blur and fade into the page, so the text sits on the picture.
            art(c, chat: chat, size: CGSize(width: width, height: height + stretch))
                // A frozen frame is enough under a 26pt blur; animating it re-blurred the crystal every frame.
                .environment(\.pauseAvatarAnimation, true)
                .blur(radius: 26)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black, location: 0.82)],
                                     startPoint: .top, endPoint: .bottom))
            LinearGradient(stops: [.init(color: .clear, location: 0.45),
                                   .init(color: Theme.background.opacity(0.35), location: 0.75),
                                   .init(color: Theme.background, location: 1)],
                           startPoint: .top, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(c.displayName)
                        .font(.system(size: 36, weight: .bold))
                        .shadow(color: .black.opacity(0.35), radius: 8)
                    HStack(spacing: 6) {
                        Circle().fill(state.dotColor).frame(width: 7, height: 7)
                        Text([model.profile(for: c) == nil ? "No gateway" : state.label, modelName]
                            .compactMap { $0 }.joined(separator: " · "))
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
                }
                actions(c, chat: chat)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
        }
        .frame(width: width, height: height + stretch)
        .offset(y: -stretch)
        .padding(.bottom, -stretch)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func art(_ c: Character, chat: GatewayChat?, size: CGSize) -> some View {
        if let photo = model.characters.photos[c.id] {
            Image(uiImage: photo)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipped()
        } else {
            ZStack {
                RadialGradient(colors: [c.color.opacity(0.35), c.color.opacity(0.08), Theme.background],
                               center: UnitPoint(x: 0.5, y: 0.4), startRadius: 0, endRadius: size.height * 0.7)
                MistAvatar(size: min(size.width, size.height) * 0.78, active: chat?.isRunning ?? false, color: c.color)
                    .offset(y: -size.height * 0.08)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
    }

    private func actions(_ c: Character, chat: GatewayChat?) -> some View {
        HStack(spacing: 8) {
            action("message.fill", "Message") {
                model.activate(c)
                Task { await chat?.openMain() }
                dismiss()
            }
            action("tray.full.fill", "Activity") {
                model.activate(c)
                model.drawerTab = .activity
                dismiss()
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { model.drawerOpen = true }
            }
            action("arrow.clockwise", "Reconnect") {
                model.activate(c)
                chat?.connection.reconnectNow()
            }
            action("ellipsis", "More") { showingMore = true }
        }
    }

    private func action(_ icon: String, _ title: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { actionLabel(icon, title) }.buttonStyle(.plain)
    }

    private func actionLabel(_ icon: String, _ title: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold))
            Text(title).font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(height: 62)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: Top bar

    private func topBar(_ c: Character, collapsed: Bool) -> some View {
        HStack {
            GlassIconButton(systemName: "chevron.down") { dismiss() }
            Spacer()
            if collapsed {
                HStack(spacing: 8) {
                    CharacterAvatar(character: c, size: 30)
                    Text(c.displayName).font(.headline)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            Spacer()
            Button("Edit") { editing = c }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .glassEffect(.regular.interactive(), in: .capsule)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background {
            if collapsed {
                Rectangle().fill(.ultraThinMaterial)
                    .overlay(Theme.background.opacity(0.6))
                    .ignoresSafeArea(edges: .top)
                    .transition(.opacity)
            }
        }
        .animation(.snappy, value: collapsed)
    }

    // MARK: Details

    private func details(_ c: Character, chat: GatewayChat?) -> some View {
        VStack(spacing: 22) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("about").font(.subheadline).foregroundStyle(Theme.secondaryText)
                    Text(c.about.isEmpty ? "No bio yet" : c.about)
                        .foregroundStyle(c.about.isEmpty ? Theme.secondaryText : Theme.text)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                divider
                row("cpu", "Agent", c.agentId ?? "Default")
                divider
                row("sparkles", "Model", chat?.mainSession?.modelName ?? "—")
                divider
                row("server.rack", "Gateway", model.profile(for: c)?.name ?? "None")
                if chat?.appSkill == .missing, c.gatewayID != nil {
                    divider
                    Button { settingUp = true } label: {
                        row("sparkles", "Rich replies", "Off · Set up", chevron: true)
                    }
                    .buttonStyle(.plain)
                }
                if let chat, !chat.otherSessions.isEmpty {
                    divider
                    Button {
                        model.activate(c)
                        model.drawerTab = .activity
                        dismiss()
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { model.drawerOpen = true }
                    } label: {
                        row("tray.full", "Activity", "\(chat.otherSessions.count)", chevron: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.hairline))

            tabPicker(c)

            Group {
                switch tab {
                case .media: mediaGrid(library.media)
                case .components: componentList(library.components)
                case .links: linkList(library.links)
                }
            }
            // Swap the content instantly; only the pill animates. Animating a height change
            // inside the scroll view is what made it jump.
            .transaction { $0.animation = nil }
        }
    }

    private var divider: some View { Divider().overlay(Theme.hairline).padding(.leading, 48) }

    private func row(_ icon: String, _ label: String, _ value: String, chevron: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(character?.color ?? Theme.accent)
                .frame(width: 22)
            Text(label).foregroundStyle(Theme.text)
            Spacer()
            Text(value).foregroundStyle(Theme.secondaryText).lineLimit(1).truncationMode(.middle)
            if chevron {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    private func tabPicker(_ c: Character) -> some View {
        HStack(spacing: 2) {
            ForEach(LibraryTab.allCases, id: \.self) { t in
                Button {
                    withAnimation(.snappy) { tab = t }
                } label: {
                    Text(t.rawValue)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tab == t ? Theme.text : Theme.secondaryText)
                        .padding(.horizontal, 16).frame(height: 38)
                        .background {
                            if tab == t {
                                Capsule().fill(Color.white.opacity(0.12))
                                    .matchedGeometryEffect(id: "pill", in: tabPill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
    }

    @ViewBuilder
    private func mediaGrid(_ items: [ChatLibrary.Media]) -> some View {
        if items.isEmpty {
            empty("photo.on.rectangle", "No media yet", "Songs, videos and images from the chat show up here.")
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
                ForEach(items) { MediaTile(item: $0) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private func componentList(_ items: [ChatLibrary.Component]) -> some View {
        if items.isEmpty {
            empty("square.grid.2x2", "No components yet", "Charts, polls, tickers and cards \(character?.displayName ?? "they") make show up here.")
        } else {
            VStack(spacing: 10) {
                ForEach(items) { item in
                    GenUIView(node: item.node).environment(\.genUIKey, item.key)
                }
            }
        }
    }

    @ViewBuilder
    private func linkList(_ urls: [URL]) -> some View {
        if urls.isEmpty {
            empty("link", "No links yet", "Links shared in the chat show up here.")
        } else {
            VStack(spacing: 0) {
                ForEach(Array(urls.enumerated()), id: \.element) { i, url in
                    if i > 0 { Divider().overlay(Theme.hairline).padding(.leading, 62) }
                    LinkRow(url: url)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.hairline))
        }
    }

    private func empty(_ icon: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(Theme.secondaryText)
            Text(title).font(.headline)
            Text(detail).font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}

// MARK: - Library

/// Media, components and links pulled out of a conversation, newest first.
struct ChatLibrary {
    struct Media: Identifiable {
        enum Kind { case image(URL), media(JSONValue) }
        let id: String
        let kind: Kind
    }

    struct Component: Identifiable {
        let id: String
        let key: String
        let node: JSONValue
    }

    private(set) var media: [Media] = []
    private(set) var components: [Component] = []
    private(set) var links: [URL] = []

    private static let mediaTypes: Set<String> = ["song", "track", "album", "media", "video", "podcast"]
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    init(messages: [ChatMessage]) {
        var seenLinks = Set<URL>()
        func addLink(_ url: URL) {
            guard url.scheme?.hasPrefix("http") == true, seenLinks.insert(url).inserted else { return }
            if MediaService.detect(url) != nil {
                media.append(Media(id: "m-\(url.absoluteString)", kind: .media(["type": "media", "url": .string(url.absoluteString)])))
            } else {
                links.append(url)
            }
        }
        func walk(_ node: JSONValue, id: String) {
            if let arr = node.array {
                for (i, n) in arr.enumerated() { walk(n, id: "\(id).\(i)") }
                return
            }
            let type = node.type
            if Self.mediaTypes.contains(type) {
                if let u = node.str("url").flatMap(URL.init(string:)) { seenLinks.insert(u) }
                media.append(Media(id: "c-\(id)", kind: .media(node)))
            } else if type == "image", let u = node.str("url").flatMap(URL.init(string:)) {
                media.append(Media(id: "c-\(id)", kind: .image(u)))
            } else if type == "link" || type == "embed", let u = node.str("url").flatMap(URL.init(string:)) {
                addLink(u)
            }
            for (i, n) in node.nodes("children").enumerated() { walk(n, id: "\(id).\(i)") }
        }

        for message in messages.reversed() {
            for part in message.parts {
                guard case .text(let partID, let text) = part else { continue }
                for seg in ReplySegmenter.split(text, baseID: partID) {
                    switch seg {
                    case .component(let id, let node):
                        components.append(Component(id: id, key: id, node: node))
                        walk(node, id: id)
                    case .text(_, let t):
                        let range = NSRange(t.startIndex..., in: t)
                        for match in Self.detector?.matches(in: t, range: range) ?? [] {
                            if let url = match.url { addLink(url) }
                        }
                    default: break
                    }
                }
            }
        }
    }
}

private struct MediaTile: View {
    @Environment(\.openURL) private var openURL
    let item: ChatLibrary.Media
    private var links = LinkMetadataStore.shared

    init(item: ChatLibrary.Media) { self.item = item }

    var body: some View {
        Color.white.opacity(0.06)
            .aspectRatio(1, contentMode: .fit)
            .overlay { content }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { if let url { openURL(url) } }
    }

    private var url: URL? {
        switch item.kind {
        case .image(let u): u
        case .media(let n): n.str("url").flatMap(URL.init(string:))
        }
    }

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .image(let u):
            CachedImage(url: u) { failed in
                if failed { Image(systemName: "photo").foregroundStyle(Theme.secondaryText) } else { ProgressView() }
            }
        case .media(let n):
            let service = MediaService.detect(url)
            ZStack(alignment: .bottomLeading) {
                if let art = n.str("artwork").flatMap(URL.init(string:)) {
                    CachedImage(url: art) { _ in Color.clear }
                } else if let u = url, let img = links.entry(u).image {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Image(systemName: service?.symbol ?? "music.note").font(.title2).foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
                HStack(spacing: 4) {
                    Image(systemName: service?.symbol ?? "play.fill").font(.system(size: 9, weight: .bold))
                    Text(n.str("title") ?? service?.name ?? "").font(.system(size: 10, weight: .semibold)).lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(6)
            }
            .task { if let u = url { links.load(u) } }
        }
    }
}

private struct LinkRow: View {
    @Environment(\.openURL) private var openURL
    let url: URL
    private var links = LinkMetadataStore.shared

    init(url: URL) { self.url = url }

    var body: some View {
        let e = links.entry(url)
        Button { openURL(url) } label: {
            HStack(spacing: 12) {
                Group {
                    if let img = e.image {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        Text(String((url.host() ?? "?").replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased())
                            .font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.accent.opacity(0.3))
                    }
                }
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.title ?? url.host() ?? url.absoluteString).font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.text).lineLimit(1)
                    Text(url.absoluteString).font(.caption).foregroundStyle(Theme.accent).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task { links.load(url) }
    }
}

@Observable
private final class StretchBox {
    var value: CGFloat = 0
}

/// Reads `StretchBox` in its own body, so stretch changes invalidate only this subtree.
private struct StretchReader<Content: View>: View {
    let box: StretchBox
    @ViewBuilder let content: (CGFloat) -> Content
    var body: some View { content(box.value) }
}
