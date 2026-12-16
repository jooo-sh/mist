import MarkdownUI
import SwiftUI

struct MessageView: View {
    let message: ChatMessage
    var chat: GatewayChat?

    var body: some View {
        switch message.role {
        case .user: UserBubble(message: message, chat: chat)
        case .assistant: AssistantTurn(parts: message.parts, chat: chat)
        case .system:
            Text(message.plainText)
                .font(.caption).foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity)
        }
    }
}

extension EnvironmentValues {
    /// The active character's color, used for your own bubbles and the send button.
    @Entry var characterColor: Color = Theme.accent
}

/// Bubble chrome shared by the list and the lifted copy shown while reacting.
struct UserBubbleBody: View {
    @Environment(\.characterColor) private var color
    let text: String
    var body: some View {
        // The pending copy of a message sent from a call still carries its tag.
        let text = MessageText.stripVia(text)
        if let reply = ReplyQuote.split(text) {
            VStack(alignment: .trailing, spacing: 3) {
                QuotedReply(quote: reply.quote)
                bubble(reply.body)
            }
        } else {
            bubble(text)
        }
    }

    private func bubble(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Theme.chatFontSize))
            .foregroundStyle(Theme.accentText)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(color, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct AssistantBubbleBody: View {
    let text: String
    var body: some View {
        // MarkdownUI drops the first block's top margin and the last block's bottom margin,
        // so the bubble padding alone sets the inset and must be symmetric.
        Group {
            switch MarkdownCache.render(text) {
            case .inline(let s):
                Text(s)
                    .foregroundStyle(.white)
                    .lineSpacing(Theme.chatFontSize * 0.18)
                    .tint(Theme.accent)
            case .blocks(let content):
                Markdown(content)
                    .markdownTheme(Theme.markdown)
                    .markdownImageProvider(MathImageProvider())
                    .markdownInlineImageProvider(MathInlineImageProvider())
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Keeps bubbles readable on wide windows (Mac, iPad); phones never reach it.
let maxMessageWidth: CGFloat = 640

struct UserBubble: View {
    let message: ChatMessage
    var chat: GatewayChat?
    var body: some View {
        let lastText = message.parts.last { if case .text = $0 { true } else { false } }?.id
        let images = message.parts.compactMap { p -> (id: String, ref: ImageRef)? in
            if case .image(let id, let ref) = p { (id, ref) } else { nil }
        }
        VStack(alignment: .trailing, spacing: 4) {
            if !images.isEmpty { ChatImageGroup(images: images) }
            ForEach(message.parts) { part in
                switch part {
                case .text(let id, let t):
                    UserBubbleBody(text: t)
                        .reactable(chat: chat, partID: id, text: t, isUser: true,
                                   theirs: id == lastText ? message.agentReaction : nil)
                default: EmptyView()
                }
            }
        }
        .padding(.leading, 56)
        .frame(maxWidth: maxMessageWidth, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct AssistantTurn: View {
    let parts: [MessagePart]
    var chat: GatewayChat?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(parts) { part in
                switch part {
                case .text(let id, let t):
                    ReplyContent(text: t, partID: id, chat: chat)
                case .image(let id, let ref):
                    ChatImageGroup(images: [(id, ref)])
                        .padding(.vertical, 2)
                case .audio(_, let url, _, let transcript):
                    VoiceNoteBubble(payload: VoiceNotePayload(text: transcript, gatewayPath: url))
                        .padding(.trailing, 40)
                        .padding(.vertical, 2)
                case .thinking, .tool:
                    EmptyView()
                }
            }
        }
        .frame(maxWidth: maxMessageWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One reply split into bubbles (blank-line separated), native components, and link cards.
struct ReplyContent: View {
    let text: String
    /// nil while in flight: no reactions and no stored component state yet.
    var partID: String?
    var chat: GatewayChat?

    var body: some View {
        ReplySegmentsView(segments: ReplySegmenter.cachedSplit(text, baseID: partID ?? "live"), partID: partID, chat: chat)
    }

    static func bareURL(_ t: String) -> URL? {
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        guard s.hasPrefix("http"), !s.contains(where: \.isWhitespace), let url = URL(string: s), url.host() != nil else { return nil }
        return url
    }
}

struct ReplySegmentsView: View {
    let segments: [ReplySegment]
    var partID: String?
    var chat: GatewayChat?
    var animateInsertion = false

    var body: some View {
        ForEach(segments) { seg in
            Group {
                switch seg {
                case .text(let id, let t):
                    if let url = ReplyContent.bareURL(t) {
                        Group {
                            if MediaService.detect(url) != nil {
                                GenMedia(node: ["type": "media", "url": .string(url.absoluteString)])
                            } else {
                                RichLinkCard(url: url)
                            }
                        }
                        .padding(.trailing, 40)
                    } else {
                        AssistantBubble(text: t, chat: partID == nil ? nil : chat, partID: partID == nil ? nil : id)
                    }
                case .voice(_, let payload):
                    VoiceNoteBubble(payload: payload)
                        .padding(.trailing, 40)
                        .padding(.vertical, 2)
                case .buildingVoice:
                    BuildingVoiceNote().padding(.trailing, 40)
                case .component(let id, let json):
                    GenUIView(node: json)
                        .environment(\.genUIKey, chat?.reactionKey(id) ?? id)
                        .padding(.trailing, 24)
                        .padding(.vertical, 2)
                case .building:
                    BuildingComponent().padding(.trailing, 24)
                case .invalid:
                    Label("Couldn't show this component", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            .transition(animateInsertion
                        ? .asymmetric(
                            insertion: .opacity.combined(with: .move(edge: .bottom)).combined(with: .scale(scale: 0.96, anchor: .bottomLeading)),
                            removal: .identity)
                        : .identity)
        }
    }
}

struct AssistantBubble: View {
    let text: String
    var chat: GatewayChat?
    var partID: String?
    var body: some View {
        AssistantBubbleBody(text: text)
            .reactable(chat: chat, partID: partID, text: text, isUser: false)
            .padding(.trailing, 40)
    }
}

// MARK: - Reactions

struct ReactionAnchorKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func reactable(chat: GatewayChat?, partID: String?, text: String, isUser: Bool, theirs: String? = nil) -> some View {
        modifier(Reactable(chat: chat, partID: partID, text: text, isUser: isUser, theirs: theirs))
    }
}

/// Long-press opens the tapback picker; a chosen reaction shows as a badge on the bubble's corner.
struct Reactable: ViewModifier {
    @Environment(AppModel.self) private var model
    let chat: GatewayChat?
    let partID: String?
    let text: String
    let isUser: Bool
    /// The character's own reaction to this message.
    var theirs: String?

    func body(content: Content) -> some View {
        if let chat, let partID, ChatLocalStore.shared.isDeleted(partID, in: chat.conversationKey) {
            EmptyView()
        } else if let chat, let partID, chat.isSelecting {
            let selected = chat.selection.contains(partID)
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
                content.allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                Haptics.selection()
                chat.toggleSelected(partID)
            }
        } else if let chat, let partID {
            let mine = model.reactions.value(for: chat.reactionKey(partID))
            let badges = [theirs, mine].compactMap { $0 }
            let emoji: String? = badges.isEmpty ? nil : badges.joined()
            // A per-bubble flag, so lifting one bubble doesn't redraw every other row.
            let lifted = chat.lifts.flag(partID).isOn
            content
                .opacity(lifted ? 0 : 1)
                .anchorPreference(key: ReactionAnchorKey.self, value: .bounds) { lifted ? [partID: $0] : [:] }
                .overlay(alignment: isUser ? .topLeading : .topTrailing) {
                    if !badges.isEmpty {
                        HStack(spacing: -6) { ForEach(badges.indices, id: \.self) { ReactionBadge(emoji: badges[$0]) } }
                            .offset(x: isUser ? -12 : 12, y: -16)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.top, emoji == nil ? 0 : 14)
                .contentShape(Rectangle())
                .swipeToReply { chat.replyTarget = ReplyTarget(partID: partID, text: Self.body(of: text)) }
                .onTapGesture(count: 2) {
                    // Double tap toggles a heart, like Messages.
                    Haptics.impact(.light)
                    let heart = ReactionStore.choices[0]
                    model.reactions.set(mine == heart ? nil : heart, for: chat.reactionKey(partID))
                }
                .onLongPressGesture(minimumDuration: 0.3) {
                    Haptics.impact(.medium)
                    chat.reactionTarget = ReactionTarget(partID: partID, text: text, isUser: isUser)
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: emoji)
        } else {
            content
        }
    }
}

extension Reactable {
    /// A message without the quote it was replying to.
    static func body(of text: String) -> String { ReplyQuote.split(text)?.body ?? text }
}

struct ReactionBadge: View {
    let emoji: String
    var body: some View {
        Text(emoji)
            .font(.system(size: 15))
            .frame(width: 32, height: 32)
            .background(Theme.bubble, in: Circle())
            .overlay(Circle().stroke(Theme.background, lineWidth: 2.5))
    }
}

/// Dims the chat, lifts a copy of the pressed bubble, and floats the emoji bar and actions around it.
struct ReactionOverlay: View {
    @Environment(AppModel.self) private var model
    let chat: GatewayChat
    let target: ReactionTarget
    let rect: CGRect
    let container: CGSize
    @State private var shown = false
    @State private var closing = false

    private let barWidth: CGFloat = CGFloat(ReactionStore.choices.count) * 44 + 12

    var body: some View {
        let key = chat.reactionKey(target.partID)
        let current = model.reactions.value(for: key)
        let roomAbove = rect.minY > 110
        let barY = min(max(roomAbove ? rect.minY - 34 : rect.maxY + 34, 40), container.height - 40)
        let menuY = min(max(roomAbove ? rect.maxY + 34 : barY + 58, 40), container.height - 30)
        // Keep the whole menu on screen.
        let menuHeight = CGFloat(current == nil ? 4 : 5) * 44
        let fitsBelow = menuY - 22 + menuHeight <= container.height - 12
        let menuTop = fitsBelow ? menuY - 22 : max(12, (roomAbove ? barY - 26 : rect.minY) - 10 - menuHeight)
        let anchorX = target.isUser ? rect.maxX - barWidth / 2 : rect.minX + barWidth / 2
        let barX = min(max(anchorX, barWidth / 2 + 12), container.width - barWidth / 2 - 12)

        ZStack(alignment: .topLeading) {
            Rectangle().fill(.black.opacity(shown ? 0.55 : 0))
                .background(.ultraThinMaterial.opacity(shown ? 0.6 : 0))
                .ignoresSafeArea()
                .onTapGesture { close() }

            Group {
                if target.isUser { UserBubbleBody(text: target.text) } else { AssistantBubbleBody(text: target.text) }
            }
            .frame(width: rect.width, height: rect.height, alignment: .topLeading)
            .scaleEffect(shown ? 1.03 : 1)
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)

            HStack(spacing: 0) {
                ForEach(ReactionStore.choices, id: \.self) { e in
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        model.reactions.set(current == e ? nil : e, for: key)
                        close()
                    } label: {
                        Text(e)
                            .font(.system(size: 24))
                            .frame(width: 40, height: 40)
                            .background(current == e ? Color.white.opacity(0.2) : .clear, in: Circle())
                            .frame(width: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .glassEffect(.regular, in: .capsule)
            .scaleEffect(shown ? 1 : 0.4, anchor: target.isUser ? .trailing : .leading)
            .opacity(shown ? 1 : 0)
            .position(x: barX, y: barY)

            VStack(spacing: 0) {
                menuButton("Reply", "arrowshape.turn.up.left") {
                    chat.replyTarget = ReplyTarget(partID: target.partID, text: Reactable.body(of: target.text))
                }
                Divider().overlay(Theme.hairline)
                let pinned = ChatLocalStore.shared.isPinned(target.partID, in: chat.conversationKey)
                menuButton(pinned ? "Unpin" : "Pin", pinned ? "pin.slash" : "pin") {
                    ChatLocalStore.shared.togglePin(.init(partID: target.partID, text: Reactable.body(of: target.text),
                                                          isUser: target.isUser), in: chat.conversationKey)
                }
                Divider().overlay(Theme.hairline)
                menuButton("Copy", "doc.on.doc") { UIPasteboard.general.string = Reactable.body(of: target.text) }
                Divider().overlay(Theme.hairline)
                menuButton("Select", "checkmark.circle") { chat.beginSelecting(target.partID) }
                if current != nil {
                    Divider().overlay(Theme.hairline)
                    menuButton("Remove reaction", "xmark.circle") { model.reactions.set(nil, for: key) }
                }
            }
            .frame(width: 210)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(shown ? 1 : 0)
            .position(x: target.isUser ? min(rect.maxX, container.width - 12) - 105 : max(rect.minX, 12) + 105,
                      y: menuTop + menuHeight / 2)
        }
        .onAppear { withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { shown = true } }
    }

    private func menuButton(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button {
            run()
            close()
        } label: {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: icon)
            }
            .font(.system(size: 15))
            .foregroundStyle(.white)
            .padding(.horizontal, 16).frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func close() {
        guard !closing else { return }
        closing = true
        withAnimation(.easeOut(duration: 0.18)) {
            shown = false
        } completion: {
            if chat.reactionTarget?.partID == target.partID {
                chat.reactionTarget = nil
            }
        }
    }
}

/// Collapsible row for a tool call, styled like an agent step.
struct ToolCard: View {
    let call: ToolCall
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    icon
                    Text(call.displayName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let args = call.arguments {
                        section("Input", args.compactDescription)
                    }
                    if let result = call.result, !result.isEmpty {
                        section(call.isError ? "Error" : "Output", result)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
                .transition(.opacity)
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.hairline))
        .padding(.trailing, 40)
    }

    @ViewBuilder private var icon: some View {
        if call.isRunning {
            ProgressView().controlSize(.mini).tint(Theme.accent).frame(width: 18)
        } else {
            Image(systemName: call.isError ? "xmark.octagon.fill" : symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(call.isError ? .red : Theme.accent)
                .frame(width: 18)
        }
    }

    private var symbol: String {
        let n = call.name.lowercased()
        if n.contains("exec") || n.contains("bash") || n.contains("shell") { return "terminal" }
        if n.contains("search") || n.contains("grep") { return "magnifyingglass" }
        if n.contains("read") || n.contains("file") { return "doc.text" }
        if n.contains("write") || n.contains("edit") { return "pencil" }
        if n.contains("web") || n.contains("fetch") || n.contains("browser") { return "globe" }
        if n.contains("memory") { return "brain" }
        return "wrench.and.screwdriver"
    }

    private func section(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(String(body.prefix(4000)))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(maxHeight: 240)
            .background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct ThinkingCard: View {
    let text: String
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                Label("Thought process", systemImage: "sparkles")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
            }
            .buttonStyle(.plain)
            if expanded {
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.leading, 4)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// The in-flight reply: completed bubbles shown in full as they finish, with a typing indicator
/// underneath until the reply is done.
struct LiveRunView: View {
    let segments: [ReplySegment]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ReplySegmentsView(segments: segments, partID: nil, chat: nil, animateInsertion: true)
            TypingIndicator()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: segments.count)
    }
}

struct TypingIndicator: View {
    @State private var phase = 0.0
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { i in
                Circle()
                    .fill(.white.opacity(0.7))
                    .frame(width: 7, height: 7)
                    .scaleEffect(1 + 0.3 * sin(phase + Double(i) * 0.9))
                    .opacity(0.5 + 0.5 * sin(phase + Double(i) * 0.9))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Theme.bubble, in: Capsule())
        .onAppear {
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = .pi * 2 }
        }
    }
}
