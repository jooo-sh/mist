import Foundation
import SwiftUI
import UIKit

/// A dark colour scheme for the whole app. Every value is read through `Theme`, so views that
/// use `Theme.*` redraw on their own when the palette changes.
struct ThemePalette: Identifiable, Equatable {
    let id: String
    let name: String
    let accent: UInt32
    let accentText: UInt32
    let background: UInt32
    let bubble: UInt32
    let card: UInt32
    let hairline: UInt32
    let text: UInt32
    let secondaryText: UInt32
    var danger: UInt32 = 0xFF6B8A

    static let all: [ThemePalette] = [
        ThemePalette(id: "mist", name: "Mist", accent: 0x4FD8FF, accentText: 0x03121C, background: 0x090C12,
                     bubble: 0x161C27, card: 0x11161F, hairline: 0x1D2430, text: 0xE4ECF5, secondaryText: 0x7D8A9C),
        ThemePalette(id: "midnight", name: "Midnight", accent: 0x8AB4FF, accentText: 0x050B18, background: 0x000000,
                     bubble: 0x151518, card: 0x0C0C0E, hairline: 0x1E1E22, text: 0xEDEDF0, secondaryText: 0x80808A),
        ThemePalette(id: "aurora", name: "Aurora", accent: 0x6EE7B7, accentText: 0x03140D, background: 0x07100D,
                     bubble: 0x13211B, card: 0x0D1814, hairline: 0x1A2B24, text: 0xE2F2EA, secondaryText: 0x7A9489),
        ThemePalette(id: "orchid", name: "Orchid", accent: 0xB69CFF, accentText: 0x0E0820, background: 0x0D0A14,
                     bubble: 0x1C1729, card: 0x14111E, hairline: 0x261F34, text: 0xECE6F7, secondaryText: 0x8D84A0),
        ThemePalette(id: "rose", name: "Rosé", accent: 0xFF8AD8, accentText: 0x1F0717, background: 0x120910,
                     bubble: 0x24151F, card: 0x1A0F17, hairline: 0x2D1B27, text: 0xF6E6F0, secondaryText: 0x9F8496),
        ThemePalette(id: "ember", name: "Ember", accent: 0xFF9E7A, accentText: 0x1E0A04, background: 0x120B09,
                     bubble: 0x251A16, card: 0x1A1210, hairline: 0x2D211C, text: 0xF4E8E2, secondaryText: 0x9C8A82),
        ThemePalette(id: "sand", name: "Sand", accent: 0xFFD166, accentText: 0x1A1203, background: 0x100E09,
                     bubble: 0x221E15, card: 0x18150F, hairline: 0x2B261B, text: 0xF3EEE2, secondaryText: 0x978F7C),
        ThemePalette(id: "graphite", name: "Graphite", accent: 0xD6DCE4, accentText: 0x0E1014, background: 0x0E0F11,
                     bubble: 0x1C1E22, card: 0x151619, hairline: 0x25272C, text: 0xECEEF1, secondaryText: 0x878B93),
    ]

    static func named(_ id: String) -> ThemePalette { all.first { $0.id == id } ?? all[0] }

    /// SwiftUI colours for this palette, built once.
    struct Colors {
        let accent, accentText, background, bubble, card, hairline, text, secondaryText, danger: Color
    }

    var colors: Colors { Self.colorCache[id] ?? Self.makeColors(self) }

    private static let colorCache: [String: Colors] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, makeColors($0)) })

    private static func makeColors(_ p: ThemePalette) -> Colors {
        Colors(accent: Color(hex: p.accent), accentText: Color(hex: p.accentText), background: Color(hex: p.background),
               bubble: Color(hex: p.bubble), card: Color(hex: p.card), hairline: Color(hex: p.hairline),
               text: Color(hex: p.text), secondaryText: Color(hex: p.secondaryText), danger: Color(hex: p.danger))
    }
}

/// App-wide preferences, stored in UserDefaults.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    enum TextSize: String, CaseIterable, Identifiable {
        case small, standard, large, extraLarge
        var id: String { rawValue }
        var label: String {
            switch self {
            case .small: "Small"
            case .standard: "Default"
            case .large: "Large"
            case .extraLarge: "Larger"
            }
        }
        var points: CGFloat {
            switch self {
            case .small: 14
            case .standard: 16
            case .large: 18
            case .extraLarge: 20
            }
        }
    }

    enum ReplyPacing: String, CaseIterable, Identifiable {
        case relaxed, natural, quick, instant
        var id: String { rawValue }
        var label: String {
            switch self {
            case .relaxed: "Relaxed"
            case .natural: "Natural"
            case .quick: "Quick"
            case .instant: "Instant"
            }
        }
        /// Multiplier on the typing pause between bubbles of one reply.
        var scale: Double {
            switch self {
            case .relaxed: 1.6
            case .natural: 1
            case .quick: 0.45
            case .instant: 0
            }
        }
    }

    var themeID: String {
        didSet {
            defaults.set(themeID, forKey: Keys.theme)
            palette = ThemePalette.named(themeID)
        }
    }
    var textSize: TextSize { didSet { defaults.set(textSize.rawValue, forKey: Keys.textSize) } }
    var replyPacing: ReplyPacing { didSet { defaults.set(replyPacing.rawValue, forKey: Keys.pacing) } }
    /// Your bubbles, the send button and components use each character's own colour (otherwise the theme accent).
    var useCharacterColors: Bool { didSet { defaults.set(useCharacterColors, forKey: Keys.characterColors) } }
    var haptics: Bool { didSet { defaults.set(haptics, forKey: Keys.haptics) } }
    var animateAvatars: Bool { didSet { defaults.set(animateAvatars, forKey: Keys.animateAvatars) } }

    /// Stored rather than looked up: every `Theme` colour reads it, many times per frame.
    private(set) var palette: ThemePalette

    @ObservationIgnored private let defaults = UserDefaults.standard

    private enum Keys {
        static let theme = "settings.theme"
        static let textSize = "settings.textSize"
        static let pacing = "settings.replyPacing"
        static let characterColors = "settings.characterColors"
        static let haptics = "settings.haptics"
        static let animateAvatars = "settings.animateAvatars"
    }

    private init() {
        let d = UserDefaults.standard
        let theme = d.string(forKey: Keys.theme) ?? ThemePalette.all[0].id
        themeID = theme
        palette = ThemePalette.named(theme)
        textSize = d.string(forKey: Keys.textSize).flatMap(TextSize.init) ?? .standard
        replyPacing = d.string(forKey: Keys.pacing).flatMap(ReplyPacing.init) ?? .natural
        useCharacterColors = d.object(forKey: Keys.characterColors) as? Bool ?? true
        haptics = d.object(forKey: Keys.haptics) as? Bool ?? true
        animateAvatars = d.object(forKey: Keys.animateAvatars) as? Bool ?? true
    }

    /// The colour used for a character's bubbles and controls.
    func accent(for characterColor: Color) -> Color {
        useCharacterColors ? characterColor : Theme.accent
    }

    func resetAppearance() {
        themeID = ThemePalette.all[0].id
        textSize = .standard
        useCharacterColors = true
    }
}

/// Light tap feedback that respects the Haptics setting.
enum Haptics {
    @MainActor static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard AppSettings.shared.haptics else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    @MainActor static func selection() {
        guard AppSettings.shared.haptics else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }
}
