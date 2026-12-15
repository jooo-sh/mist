import MarkdownUI
import SwiftUI

enum Theme {
    // Mist palette
    static let accent = Color(hex: 0x4FD8FF)
    static let mist = Color(hex: 0x4FD8FF)
    static let accentText = Color(hex: 0x03121C)
    static let background = Color(hex: 0x090C12)
    static let bubble = Color(hex: 0x161C27)
    static let card = Color(hex: 0x11161F)
    static let hairline = Color(hex: 0x1D2430)
    static let text = Color(hex: 0xE4ECF5)
    static let secondaryText = Color(hex: 0x7D8A9C)
    static let danger = Color(hex: 0xFF6B8A)

    static let markdown = MarkdownUI.Theme()
        .text { ForegroundColor(.white); FontSize(16) }
        .link { ForegroundColor(accent) }
        .code { FontFamilyVariant(.monospaced); FontSize(.em(0.88)); BackgroundColor(Color.white.opacity(0.08)) }
        .strong { FontWeight(.semibold) }
        .heading1 { c in c.label.markdownMargin(top: 8, bottom: 4).markdownTextStyle { FontWeight(.bold); FontSize(20) } }
        .heading2 { c in c.label.markdownMargin(top: 8, bottom: 4).markdownTextStyle { FontWeight(.bold); FontSize(18) } }
        .heading3 { c in c.label.markdownMargin(top: 6, bottom: 2).markdownTextStyle { FontWeight(.semibold); FontSize(16) } }
        .paragraph { c in c.label.relativeLineSpacing(.em(0.18)).markdownMargin(top: 0, bottom: 8) }
        .listItem { c in c.label.markdownMargin(top: .em(0.2)) }
        .codeBlock { c in
            ScrollView(.horizontal, showsIndicators: false) {
                c.label
                    .markdownTextStyle { FontFamilyVariant(.monospaced); FontSize(13); ForegroundColor(.white.opacity(0.9)) }
                    .padding(12)
            }
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topTrailing) { CopyButton(text: c.content).padding(6) }
            .markdownMargin(top: 4, bottom: 8)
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
