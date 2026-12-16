import SwiftUI

struct ChatScreen: View {
    @Environment(AppModel.self) private var model
    let chat: GatewayChat
    let character: Character
    @State private var commandPick: CommandPick?
    @State private var viewerImage: ImageViewerItem?
    @State private var calling = false

    var body: some View {
        ZStack(alignment: .top) {
            Theme.background.ignoresSafeArea()

            let hasPins = !ChatLocalStore.shared.pins(chat.conversationKey).isEmpty
            MessageList(chat: chat)
                .safeAreaInset(edge: .top) {
                    Color.clear.frame(height: (chat.isViewingOther ? 136 : 100) + (hasPins ? 52 : 0))
                }
                .safeAreaInset(edge: .bottom) {
                    if chat.isSelecting {
                        SelectionBar(chat: chat).transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        Composer(chat: chat) { onPick in commandPick = CommandPick(onPick: onPick) }
                    }
                }
                .animation(.snappy, value: chat.isSelecting)

            header

            if let item = viewerImage {
                ImageViewer(item: item) { withAnimation(.easeOut(duration: 0.2)) { viewerImage = nil } }
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .environment(\.openChatImage, OpenChatImageAction { image, caption in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            withAnimation(.easeOut(duration: 0.2)) { viewerImage = ImageViewerItem(image: image, caption: caption) }
        })
        // Presented here, not in the composer, so the Mac panel covers the whole chat.
        .appSheet(item: $commandPick) { pick in
            CommandBrowser(commands: chat.commands, onPick: pick.onPick)
                .environment(\.characterColor, AppSettings.shared.accent(for: character.color))
        }
        .environment(\.characterColor, AppSettings.shared.accent(for: character.color))
        .environment(\.gatewayConnection, chat.connection)
        .environment(\.sendMessage) { text in Task { await chat.send(text, attachments: []) } }
        .overlayPreferenceValue(ReactionAnchorKey.self) { anchors in
            GeometryReader { geo in
                if let target = chat.reactionTarget, let anchor = anchors[target.partID] {
                    ReactionOverlay(chat: chat, target: target, rect: geo[anchor], container: geo.size)
                }
            }
        }
        .fullScreenCover(isPresented: $calling) {
            CallView(chat: chat, character: character).environment(model)
        }
        .task(id: chat.characterID) {
            if chat.connection.state == .connected, !chat.hasBootstrapped, !chat.isLoadingHistory {
                chat.scheduleBootstrap()
            }
        }
    }

    private var header: some View {
        ZStack(alignment: .top) {
            LinearGradient(stops: [.init(color: Theme.background, location: 0),
                                   .init(color: Theme.background.opacity(0.95), location: 0.6),
                                   .init(color: Theme.background.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 140)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)

            HStack(alignment: .top) {
                if !model.splitLayout {
                    GlassIconButton(systemName: "line.3.horizontal") {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { model.drawerOpen.toggle() }
                    }
                }
                Spacer()
                GlassIconButton(systemName: "phone.fill") { calling = true }
                    .accessibilityLabel("Call \(character.displayName)")
                GlassIconButton(systemName: "tray.full") {
                    model.drawerTab = .activity
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { model.drawerOpen = true }
                }
                .accessibilityLabel("Activity")
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)

            Button { model.showingContact = true } label: {
                VStack(spacing: -6) {
                    CharacterAvatar(character: character, size: 56, active: chat.isRunning)
                        .environment(\.pauseAvatarAnimation, model.drawerOpen || model.showingContact)
                    statusPill
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(character.displayName), view contact")

            if chat.isViewingOther {
                Button {
                    Task { await chat.openMain() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                        Text(chat.selectedTitle).lineLimit(1)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
                .buttonStyle(.plain)
                .padding(.top, 96)
                .padding(.horizontal, 60)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            PinnedBar(chat: chat)
                .padding(.top, chat.isViewingOther ? 136 : 100)
        }
        .animation(.snappy, value: chat.isViewingOther)
    }

    private var statusPill: some View {
        let label = connectionLabel ?? chat.statusLabel
        return VStack(spacing: 0) {
            HStack(spacing: 3) {
                Text(character.displayName)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.secondaryText)
            }
            .font(.system(size: 12, weight: .semibold))
            if let label {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
        .animation(.snappy, value: label)
    }

    private var connectionLabel: String? {
        switch chat.connection.state {
        case .connected: return nil
        case .connecting, .idle: return "Connecting…"
        case .pairing: return "Waiting for approval"
        case .failed: return "Offline"
        }
    }
}

struct MessageList: View {
    let chat: GatewayChat

    var body: some View {
        let messages = chat.messages.filter(\.isVisible)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ConnectionBanner(connection: chat.connection)

                    if (chat.isLoadingHistory || (chat.connection.state == .connecting && !chat.hasBootstrapped)) && chat.messages.isEmpty {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                    }

                    ForEach(Array(messages.enumerated()), id: \.element.id) { i, m in
                        if shouldShowTime(i, in: messages), let ts = m.timestamp {
                            Text(ts.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2.weight(.medium)).foregroundStyle(Theme.secondaryText)
                                .frame(maxWidth: .infinity).padding(.top, 18).padding(.bottom, 2)
                        }
                        MessageView(message: m, chat: chat)
                            .background {
                                if chat.highlightedMessage == m.id {
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(Theme.accent.opacity(0.16))
                                        .padding(.horizontal, -8)
                                        .transition(.opacity)
                                }
                            }
                            .animation(.easeInOut(duration: 0.3), value: chat.highlightedMessage == m.id)
                            .padding(.top, gap(before: i, in: messages))
                    }

                    if let pending = chat.optimisticUser {
                        MessageView(message: pending).padding(.top, 14)
                    }

                    if chat.isRunning {
                        LiveRunView(segments: chat.liveBubbles).padding(.top, 14)
                    }

                    if let err = chat.lastError {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .padding(.top, 12)
                    }

                    Color.clear.frame(height: 12).id("bottom")
                }
                .padding(.horizontal, 16)
            }
            // Fresh ScrollView when transitioning from empty -> populated so .defaultScrollAnchor(.bottom)
            // + LazyVStack never gets stuck rendering blank on initial load.
            .id(chat.messages.isEmpty ? "empty" : "loaded")
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: chat.messages.count) { oldCount, newCount in
                if oldCount > 0 && newCount > 0 {
                    withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onChange(of: chat.messages.last?.id) { _, _ in
                if !chat.messages.isEmpty {
                    withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onChange(of: chat.liveBubbles.count) { _, _ in
                withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: chat.isRunning) { _, running in
                if running {
                    withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .onChange(of: chat.scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(target, anchor: .center) }
                chat.scrollTarget = nil
            }
            .onChange(of: chat.optimisticUser?.id) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .refreshable { await chat.reloadHistory() }
        }
    }

    /// Tight within a run of one sender, roomier when the speaker changes.
    private func gap(before i: Int, in messages: [ChatMessage]) -> CGFloat {
        guard i > 0 else { return 4 }
        if shouldShowTime(i, in: messages) { return 6 }
        return messages[i - 1].role == messages[i].role ? 4 : 14
    }

    private func shouldShowTime(_ i: Int, in messages: [ChatMessage]) -> Bool {
        guard let ts = messages[i].timestamp else { return false }
        guard i > 0, let prev = messages[i - 1].timestamp else { return true }
        return ts.timeIntervalSince(prev) > 30 * 60
    }
}

struct ConnectionBanner: View {
    let connection: GatewayConnection

    var body: some View {
        switch connection.state {
        case .pairing(let requestId):
            VStack(alignment: .leading, spacing: 8) {
                Label("Approve this iPhone on the gateway", systemImage: "lock.shield")
                    .font(.subheadline.weight(.semibold))
                Text("Run this on the OpenClaw host, then the app will connect automatically:")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                let cmd = "openclaw devices approve \(requestId ?? "<requestId>")"
                HStack {
                    Text(cmd).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    Spacer()
                    CopyButton(text: cmd)
                }
                .padding(10)
                .background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
        case .failed(let reason):
            HStack {
                Label(reason, systemImage: "wifi.exclamationmark").font(.footnote).lineLimit(2)
                Spacer()
                Button("Retry") { connection.reconnectNow() }.font(.footnote.weight(.semibold))
            }
            .padding(12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        default:
            EmptyView()
        }
    }
}

struct CommandPick: Identifiable {
    let id = UUID()
    let onPick: (SlashCommand) -> Void
}
