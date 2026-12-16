import SwiftUI

/// Chats: one row per character (their main conversation), like a messaging app.
/// Activity: the active character's other sessions (automations, dashboards, sub-chats).
struct DrawerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pauseAvatarAnimation) private var parentPaused
    @State private var search = ""
    @State private var hits: [AppModel.SearchHit] = []
    @State private var searching = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            KitSegmented(options: AppModel.DrawerTab.allCases, selection: $model.drawerTab) { $0.rawValue }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)

            // Both lists stay alive (and keep their scroll position); switching only crossfades.
            ZStack {
                tabList(.chats) { chats }
                tabList(.activity) { activity }
            }
            .animation(.easeInOut(duration: 0.16), value: model.drawerTab)
            .task(id: search) {
                let q = search.trimmingCharacters(in: .whitespaces)
                guard q.count >= 2 else { hits = []; searching = false; return }
                searching = true
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                let found = await model.searchMessages(q)
                guard !Task.isCancelled else { return }
                hits = found
                searching = false
            }

            bottomBar.padding(.horizontal, 16).padding(.bottom, 8)
        }
        .foregroundStyle(.white)
    }

    // MARK: Chats

    @ViewBuilder private var chats: some View {
        let rows = model.characters.visible.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) ||
                (model.previews[$0.id]?.text.localizedCaseInsensitiveContains(search) ?? false)
        }
        ForEach(rows) { c in
            CharacterRow(character: c, selected: c.id == model.characters.activeID) {
                if c.id != model.characters.activeID { model.activate(c) }
                Task { await model.chat(for: c)?.openMain() }
                closeAfterSwap()
            }
            .contextMenu {
                Button("View contact", systemImage: "person.crop.circle") {
                    model.activate(c)
                    close()
                    model.showingContact = true
                }
                Button("Edit", systemImage: "pencil") { model.editingCharacter = c }
                Button("Hide", systemImage: "eye.slash") {
                    Haptics.impact(.medium)
                    withAnimation(.snappy) { model.hide(c) }
                }
            }
        }
        if search.trimmingCharacters(in: .whitespaces).count >= 2 {
            messageResults
        }
        if let gatewayID = model.activeCharacter?.gatewayID ?? model.store.profiles.first?.id, search.isEmpty {
            DrawerRow(icon: "person.2.badge.plus", title: "Add agents", selected: false) {
                model.agentSetup = AgentSetupTarget(gatewayID: gatewayID)
            }
            .foregroundStyle(Theme.secondaryText)
            .padding(.top, 4)
        }
        if search.isEmpty {
            DrawerRow(icon: "person.crop.circle.badge.plus", title: "New character", selected: false) {
                model.editingCharacter = model.newCharacter()
            }
            .foregroundStyle(Theme.secondaryText)
        }
        if !model.store.profiles.isEmpty, search.isEmpty {
            DrawerRow(icon: "puzzlepiece.extension", title: "Connectors", selected: false) {
                model.openConnectors()
            }
            .foregroundStyle(Theme.secondaryText)
        }
    }

    @ViewBuilder private var messageResults: some View {
        sectionHeader("Messages").padding(.top, 12)
        if hits.isEmpty {
            Text(searching ? "Searching…" : "No messages found")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 18).padding(.vertical, 6)
        }
        ForEach(hits) { hit in
            Button { model.open(hit) } label: {
                HStack(alignment: .top, spacing: 12) {
                    CharacterAvatar(character: hit.character, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(hit.character.displayName).font(.system(size: 14, weight: .semibold))
                            Spacer()
                            if let d = hit.date {
                                Text(CharacterRow.relative(d)).font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                        }
                        (hit.isUser ? Text("You: ").foregroundStyle(Theme.secondaryText.opacity(0.8)) : Text(""))
                            + Text(hit.snippet).foregroundStyle(Theme.secondaryText)
                    }
                    .font(.system(size: 13))
                    .lineLimit(2)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 6)
        }
    }

    // MARK: Activity

    @ViewBuilder private var activity: some View {
        if let chat = model.activeChat, let c = model.activeCharacter {
            sectionHeader("\(c.displayName)'s activity")
            let rows = chat.otherSessions.filter {
                search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) ||
                    ($0.preview?.localizedCaseInsensitiveContains(search) ?? false)
            }
            if rows.isEmpty {
                Text(chat.connection.state == .connected ? "Nothing here yet. Automations and other sessions show up here." : "Not connected")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 18).padding(.vertical, 6)
            }
            ForEach(rows) { row in
                SessionRowView(row: row, selected: row.key == chat.selectedKey) {
                    Task { await chat.open(row.key) }
                    closeAfterSwap()
                }
            }
        } else {
            Text("Pick a character first").font(.footnote).foregroundStyle(Theme.secondaryText).padding(.horizontal, 18)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            GlassIconButton(systemName: "gearshape") { model.showingSettings = true }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText)
                TextField("Search", text: $search)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .glassEffect(.regular, in: .capsule)
        }
    }

    private func tabList<Content: View>(_ tab: AppModel.DrawerTab, @ViewBuilder _ content: () -> Content) -> some View {
        let shown = model.drawerTab == tab
        return ScrollView {
            VStack(alignment: .leading, spacing: 2) { content() }
        }
        .scrollIndicators(.hidden)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        .environment(\.pauseAvatarAnimation, parentPaused || !shown)
    }

    private func sectionHeader(_ t: String) -> some View {
        Text(t.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 18)
            .padding(.bottom, 6)
    }

    /// Lets the new chat render while the drawer is still open, then slides it shut, so the
    /// rebuild doesn't land in the middle of the close animation.
    private func closeAfterSwap() {
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            close()
        }
    }

    private func close() {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { model.drawerOpen = false }
    }
}

struct CharacterRow: View {
    @Environment(AppModel.self) private var model
    let character: Character
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let preview = model.previews[character.id]
        let state = model.status(of: character)
        Button(action: action) {
            HStack(spacing: 12) {
                CharacterAvatar(character: character, size: 52)
                    .overlay(alignment: .bottomTrailing) {
                        if state == .connected {
                            Circle().fill(.green).frame(width: 11, height: 11)
                                .overlay(Circle().stroke(Theme.background, lineWidth: 2))
                                .offset(x: -5, y: -5)
                        }
                    }
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(character.displayName).font(.system(size: 16, weight: .semibold))
                        Spacer()
                        if let d = preview?.date {
                            Text(Self.relative(d)).font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    let draft = ChatLocalStore.shared.draft(GatewayChat.mainDraftKey(character.id))
                    Group {
                        if !draft.isEmpty {
                            Text("Draft: ").foregroundStyle(Theme.danger) + Text(draft).foregroundStyle(Theme.secondaryText)
                        } else {
                            Text(preview?.text ?? (character.about.isEmpty ? "Say hi" : character.about))
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .font(.system(size: 14))
                    .lineLimit(2)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(selected ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    static func relative(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
        if d.timeIntervalSinceNow > -6 * 86_400 { return d.formatted(.dateTime.weekday(.wide)) }
        return d.formatted(date: .numeric, time: .omitted)
    }
}

struct SessionRowView: View {
    let row: SessionRow
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: Self.symbol(for: row))
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).font(.system(size: 15, weight: .medium)).lineLimit(1)
                    if let p = row.preview, !p.isEmpty {
                        Text(p).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if row.isRunning { ProgressView().controlSize(.mini).tint(Theme.accent) }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(selected ? Color.white.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    static func symbol(for row: SessionRow) -> String {
        let t = row.title.lowercased()
        if t.hasPrefix("automation") || row.key.contains(":cron:") { return "clock.arrow.circlepath" }
        if t.contains("dashboard") || row.key.contains("dashboard") { return "rectangle.3.group" }
        if row.key.contains("subagent") { return "person.2" }
        return "text.bubble"
    }
}

struct DrawerRow: View {
    let icon: String
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 18)).frame(width: 52)
                Text(title).font(.system(size: 15, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }
}
