import SwiftUI
import UIKit

/// Replaces the composer while selecting bubbles, like Telegram's select mode.
struct SelectionBar: View {
    let chat: GatewayChat
    @State private var confirmDelete = false
    @State private var confirmClear = false

    var body: some View {
        let count = chat.selection.count
        HStack(spacing: 6) {
            Button { withAnimation(.snappy) { chat.endSelecting() } } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")

            Text(count == 1 ? "1 selected" : "\(count) selected")
                .font(.system(size: 15, weight: .semibold))
                .contentTransition(.numericText())

            Spacer(minLength: 8)

            Button("Clear chat") { confirmClear = true }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.danger)
                .buttonStyle(.plain)
                .padding(.horizontal, 8)

            icon("doc.on.doc", "Copy", enabled: count > 0) {
                UIPasteboard.general.string = selectedTexts().joined(separator: "\n\n")
                Haptics.impact(.light)
                withAnimation(.snappy) { chat.endSelecting() }
            }
            icon("trash", "Delete", enabled: count > 0, tint: Theme.danger) { confirmDelete = true }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .confirm(count == 1 ? "Delete this message?" : "Delete \(count) messages?", isPresented: $confirmDelete,
                 message: "They're removed from this device only. The agent still remembers them.",
                 action: "Delete for me") {
            ChatLocalStore.shared.delete(chat.selection, in: chat.conversationKey)
            withAnimation(.snappy) { chat.endSelecting() }
        }
        .confirm("Clear this chat?", isPresented: $confirmClear,
                 message: "Starts a fresh conversation on the gateway. The agent forgets everything in this chat.",
                 action: "Clear chat") {
            Task { await chat.clearConversation() }
        }
    }

    private func icon(_ name: String, _ label: String, enabled: Bool, tint: Color = .white,
                      _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(enabled ? tint : Theme.secondaryText.opacity(0.5))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    /// Selected bubbles' text, in conversation order.
    private func selectedTexts() -> [String] {
        var out: [String] = []
        for m in chat.messages {
            for part in m.parts {
                guard case .text(let id, let t) = part else { continue }
                if m.role == .user {
                    if chat.selection.contains(id) { out.append(Reactable.body(of: t)) }
                } else {
                    for seg in ReplySegmenter.cachedSplit(t, baseID: id) {
                        if case .text(let sid, let st) = seg, chat.selection.contains(sid) { out.append(st) }
                    }
                }
            }
        }
        return out
    }
}

/// The latest pin under the header. Tapping jumps to it, then steps back through older pins.
struct PinnedBar: View {
    let chat: GatewayChat
    @State private var index: Int?

    var body: some View {
        let pins = ChatLocalStore.shared.pins(chat.conversationKey)
        if !pins.isEmpty {
            let i = min(index ?? pins.count - 1, pins.count - 1)
            let pin = pins[i]
            Button {
                chat.jump(toPart: pin.partID)
                index = i == 0 ? pins.count - 1 : i - 1
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .rotationEffect(.degrees(45))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pins.count > 1 ? "Pinned \(i + 1) of \(pins.count)" : "Pinned")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                        Text(ReplyQuote.display(pin.text))
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).padding(.vertical, 7)
                .frame(maxWidth: 480)
                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Unpin", systemImage: "pin.slash") {
                    ChatLocalStore.shared.togglePin(pin, in: chat.conversationKey)
                    index = nil
                }
            }
            .padding(.horizontal, 16)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
