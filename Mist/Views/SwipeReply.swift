import SwiftUI
import UIKit

// Replies quote the original as a Markdown blockquote at the top of the message, so the agent
// sees what you're answering and the app can show it above your bubble after a reload.

/// The bubble you're replying to, shown above the composer until you send or cancel.
struct ReplyTarget: Equatable {
    let partID: String
    let text: String
}

enum ReplyQuote {
    private static let maxQuote = 280

    /// `text` with `quote` prepended as a blockquote.
    static func compose(quote: String, text: String) -> String {
        var q = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.count > maxQuote {
            q = q.prefix(maxQuote).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        let lines = q.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { "> \($0)" }
        return lines.joined(separator: "\n") + "\n\n" + text
    }

    /// Splits a leading blockquote off a message; nil when there isn't one or nothing follows it.
    static func split(_ text: String) -> (quote: String, body: String)? {
        guard text.hasPrefix(">") else { return nil }
        var lines = text.components(separatedBy: "\n")[...]
        var quote: [String] = []
        while let first = lines.first, first.hasPrefix(">") {
            quote.append(String(first.dropFirst().drop { $0 == " " }))
            lines = lines.dropFirst()
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, !body.isEmpty else { return nil }
        return (quote.joined(separator: "\n"), body)
    }

    /// One-line display text for a quote, without Markdown markers.
    static func display(_ quote: String) -> AttributedString {
        let flat = quote.replacingOccurrences(of: "\n", with: " ")
        return (try? AttributedString(markdown: flat, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(flat)
    }
}

/// The quoted message above one of your replies.
struct QuotedReply: View {
    let quote: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.system(size: 10, weight: .semibold))
            Text(ReplyQuote.display(quote))
                .lineLimit(2)
        }
        .font(.system(size: Theme.chatFontSize - 3))
        .foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Theme.bubble.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.hairline))
    }
}

/// "Replying to …" above the composer.
struct ReplyChip: View {
    let quote: String
    var onCancel: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Replying to")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                Text(ReplyQuote.display(quote))
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel reply")
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - Swipe to reply

@MainActor
enum SwipeReply {
    /// True while a bubble is being swiped, so the drawer's own swipe stands down.
    static var isActive = false
}

extension View {
    /// Swipe the bubble right to reply. Touch screens only; on Mac, use Reply in the long-press menu.
    func swipeToReply(perform: @escaping () -> Void) -> some View {
        #if targetEnvironment(macCatalyst)
        self
        #else
        modifier(SwipeToReply(perform: perform))
        #endif
    }
}

#if !targetEnvironment(macCatalyst)
private struct SwipeToReply: ViewModifier {
    let perform: () -> Void
    @State private var offset: CGFloat = 0
    @State private var armed = false
    private let threshold: CGFloat = 56

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .background(alignment: .leading) {
                if offset > 0 {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(armed ? Theme.background : Theme.secondaryText)
                        .frame(width: 30, height: 30)
                        .background(armed ? Theme.accent : Theme.bubble, in: Circle())
                        .scaleEffect(armed ? 1 : 0.6 + 0.4 * min(offset / threshold, 1))
                        .opacity(min(offset / (threshold * 0.6), 1))
                        .offset(x: min(offset, threshold) - 40)
                        .allowsHitTesting(false)
                }
            }
            .gesture(RightPan(onChanged: changed, onEnded: ended))
    }

    private func changed(_ x: CGFloat) {
        let t = max(0, x)
        // Rubber-band past the threshold.
        offset = t <= threshold ? t : threshold + (t - threshold) * 0.25
        let nowArmed = t >= threshold
        if nowArmed != armed {
            armed = nowArmed
            if nowArmed { Haptics.impact(.light) }
        }
    }

    private func ended(_ completed: Bool) {
        if completed && armed { perform() }
        armed = false
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { offset = 0 }
    }
}

/// A rightward horizontal pan that leaves vertical drags to the scroll view.
private struct RightPan: UIGestureRecognizerRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: (Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return v.x > 0 && v.x > abs(v.y) * 1.5
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed:
            SwipeReply.isActive = true
            onChanged(pan.translation(in: pan.view).x)
        case .ended, .cancelled, .failed:
            SwipeReply.isActive = false
            onEnded(pan.state == .ended)
        default: break
        }
    }
}
#endif
