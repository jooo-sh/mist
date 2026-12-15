import MarkdownUI
import SwiftUI

enum Theme {
    // Read through `AppSettings`, so views redraw when the theme changes.
    private static var p: ThemePalette { AppSettings.shared.palette }
    static var accent: Color { Color(hex: p.accent) }
    static var mist: Color { Color(hex: p.accent) }
    static var accentText: Color { Color(hex: p.accentText) }
    static var background: Color { Color(hex: p.background) }
    static var bubble: Color { Color(hex: p.bubble) }
    static var card: Color { Color(hex: p.card) }
    static var hairline: Color { Color(hex: p.hairline) }
    static var text: Color { Color(hex: p.text) }
    static var secondaryText: Color { Color(hex: p.secondaryText) }
    static var danger: Color { Color(hex: p.danger) }
    /// Body size for chat bubbles, from the Text size setting.
    static var chatFontSize: CGFloat { AppSettings.shared.textSize.points }

    static var markdown: MarkdownUI.Theme {
        let key = "\(p.id)-\(chatFontSize)"
        if let cached = markdownCache[key] { return cached }
        let t = makeMarkdown(accent: accent, size: chatFontSize)
        markdownCache[key] = t
        return t
    }

    nonisolated(unsafe) private static var markdownCache: [String: MarkdownUI.Theme] = [:]

    private static func makeMarkdown(accent: Color, size: CGFloat) -> MarkdownUI.Theme {
        MarkdownUI.Theme()
        .text { ForegroundColor(.white); FontSize(size) }
        .link { ForegroundColor(accent) }
        .code { FontFamilyVariant(.monospaced); FontSize(.em(0.88)); BackgroundColor(Color.white.opacity(0.08)) }
        .strong { FontWeight(.semibold) }
        .heading1 { c in c.label.markdownMargin(top: 8, bottom: 4).markdownTextStyle { FontWeight(.bold); FontSize(size + 4) } }
        .heading2 { c in c.label.markdownMargin(top: 8, bottom: 4).markdownTextStyle { FontWeight(.bold); FontSize(size + 2) } }
        .heading3 { c in c.label.markdownMargin(top: 6, bottom: 2).markdownTextStyle { FontWeight(.semibold); FontSize(size) } }
        .paragraph { c in c.label.relativeLineSpacing(.em(0.18)).markdownMargin(top: 0, bottom: 8) }
        .listItem { c in c.label.markdownMargin(top: .em(0.2)) }
        .codeBlock { c in
            ScrollView(.horizontal, showsIndicators: false) {
                c.label
                    .markdownTextStyle { FontFamilyVariant(.monospaced); FontSize(size - 3); ForegroundColor(.white.opacity(0.9)) }
                    .padding(12)
            }
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topTrailing) { CopyButton(text: c.content).padding(6) }
            .markdownMargin(top: 4, bottom: 8)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
    }
}

/// Circular Liquid Glass button used in the floating header.
struct GlassIconButton: View {
    let systemName: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
    }
}
