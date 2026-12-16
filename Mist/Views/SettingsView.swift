import SwiftUI
import UIKit

/// Settings. Narrow windows (and iPhone) get one scrolling column; wide windows get a category
/// sidebar beside the selected page, using the whole window.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    private var dismiss = SheetDismiss()
    @State private var category: Category = .appearance
    @State private var confirmClearReactions = false
    @State private var cacheCleared = false
    @State private var copiedDeviceID = false

    private var settings: AppSettings { AppSettings.shared }

    enum Category: String, CaseIterable, Identifiable {
        case appearance = "Appearance", chat = "Chat", characters = "Characters", gateways = "Gateways",
             notifications = "Notifications", storage = "Storage", about = "About"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .appearance: "paintpalette"
            case .chat: "bubble.left.and.bubble.right"
            case .characters: "person.2"
            case .gateways: "server.rack"
            case .notifications: "bell.badge"
            case .storage: "internaldrive"
            case .about: "info.circle"
            }
        }
    }

    static let splitMinWidth: CGFloat = 760

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= Self.splitMinWidth {
                split
            } else {
                KitPage(title: "Settings") {
                    ForEach(Category.allCases) { page($0) }
                }
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .confirm("Clear all reactions?", isPresented: $confirmClearReactions,
                 action: "Clear \(model.reactions.count) reactions") { model.reactions.removeAll() }
        .onChange(of: settings.themeID) { Haptics.selection() }
    }

    // MARK: Wide layout

    private var split: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    GlassIconButton(systemName: "xmark") { dismiss() }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                Text("Settings")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 12)
                ForEach(Category.allCases) { c in
                    Button { category = c } label: {
                        HStack(spacing: 12) {
                            Image(systemName: c.icon)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(category == c ? Theme.accent : Theme.secondaryText)
                                .frame(width: 24)
                            Text(c.rawValue).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(category == c ? Color.white.opacity(0.08) : .clear,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 8)
                }
                Spacer()
            }
            .frame(width: 250)
            .background(Theme.card.opacity(0.35).ignoresSafeArea())

            Theme.hairline.frame(width: 1).ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(category.rawValue)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 6)
                    page(category)
                }
                .padding(.horizontal, 28)
                .padding(.top, 64)
                .padding(.bottom, 40)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .id(category)
        }
    }

    // MARK: Pages

    @ViewBuilder private func page(_ c: Category) -> some View {
        switch c {
        case .appearance: appearance
        case .chat: chat
        case .characters: characters
        case .gateways: gateways
        case .notifications: NotificationSettingsSection()
        case .storage: storage
        case .about: about
        }
    }

    @ViewBuilder private var appearance: some View {
        @Bindable var settings = settings
        KitSection("Theme") {
            ThemePicker(selection: $settings.themeID).padding(12)
            ThemePreviewChat().padding(12)
        }
        KitSection("Text", footer: settings.useCharacterColors
                   ? "Your bubbles and the send button use each character's color."
                   : "Your bubbles and the send button use the theme's accent.") {
            KitSegmentedRow(title: "Text size", icon: "textformat.size", options: AppSettings.TextSize.allCases,
                            selection: $settings.textSize) { $0.label }
            KitToggleRow("Character colors", icon: "paintbrush", isOn: $settings.useCharacterColors)
        }
        AppIconSettingsSection()
    }

    @ViewBuilder private var chat: some View {
        @Bindable var settings = settings
        KitSection("Chat", footer: "Pacing sets the typing pause between bubbles of a multi-part reply. Turning off animated avatars saves battery.") {
            KitSegmentedRow(title: "Reply pacing", icon: "timer", options: AppSettings.ReplyPacing.allCases,
                            selection: $settings.replyPacing) { $0.label }
            KitToggleRow("Haptics", icon: "hand.tap", isOn: $settings.haptics)
            KitToggleRow("Animated avatars", icon: "sparkles", isOn: $settings.animateAvatars)
        }
    }

    @ViewBuilder private var characters: some View {
        KitSection("Characters") {
            ForEach(model.characters.visible) { c in
                Button {
                    open { model.editingCharacter = c }
                } label: {
                    HStack(spacing: 12) {
                        CharacterAvatar(character: c, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.displayName).foregroundStyle(Theme.text)
                            Text(model.profile(for: c)?.name ?? "No gateway")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                        if model.characters.activeID == c.id {
                            Text("Active").font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(KitRowButtonStyle())
            }
            KitRow("Add a character", icon: "plus") {
                open { model.editingCharacter = model.newCharacter() }
            }
            .disabled(model.store.profiles.isEmpty)
        }
        HiddenCharactersSection()
    }

    private var gateways: some View {
        KitSection("Gateways", footer: "Each character connects through one of these. Connectors add tools, services and skills to a gateway.") {
            ForEach(model.store.profiles) { p in
                Button {
                    open { model.editing = p }
                } label: {
                    HStack(spacing: 12) {
                        let state = model.status(ofGateway: p.id)
                        Circle().fill(state.dotColor).frame(width: 8, height: 8).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).foregroundStyle(Theme.text)
                            Text(p.url).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                        Spacer()
                        Text(state.label).font(.caption).foregroundStyle(Theme.secondaryText)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(KitRowButtonStyle())
            }
            KitRow("Add a gateway", icon: "plus") {
                open { model.editing = GatewayProfile(name: "", url: "") }
            }
            if !model.store.profiles.isEmpty {
                KitRow("Connectors", icon: "puzzlepiece.extension", chevron: true) {
                    model.pendingConnectors = model.activeCharacter?.gatewayID.map { ConnectorsTarget(gatewayID: $0, agentId: model.activeCharacter?.agentId) }
                        ?? ConnectorsTarget(gatewayID: model.store.profiles[0].id)
                    dismiss()
                }
            }
        }
    }

    private var storage: some View {
        KitSection("Storage", footer: "Reactions are only stored on this device. Chat history stays on your gateways.") {
            KitRow("Clear media cache", icon: "photo.stack", action: {
                ImageCache.shared.removeAll()
                VoiceNoteStore.shared.removeAll()
                MarkdownCache.removeAll()
                Haptics.impact()
                cacheCleared = true
            }) {
                if cacheCleared { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
            KitRow("Clear reactions", icon: "heart.slash", role: .destructive) { confirmClearReactions = true }
                .disabled(model.reactions.count == 0)
        }
    }

    private var about: some View {
        KitSection("About") {
            KitRow("Version", icon: "number", value: Self.version)
            KitRow("Device ID", icon: "key", action: {
                UIPasteboard.general.string = model.identity.deviceId
                Haptics.impact()
                copiedDeviceID = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copiedDeviceID = false }
            }) {
                Text(copiedDeviceID ? "Copied" : String(model.identity.deviceId.prefix(16)) + "…")
                    .font(.system(.footnote, design: .monospaced))
            }
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    /// Opens another sheet after this one finishes dismissing.
    private func open(_ present: @escaping () -> Void) {
        dismiss()
        Task { try? await Task.sleep(for: .milliseconds(350)); present() }
    }
}

// MARK: - Theme picker

private struct ThemePicker: View {
    @Binding var selection: String

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 70, maximum: 120), spacing: 10)], spacing: 14) {
            ForEach(ThemePalette.all) { palette in
                swatch(palette)
            }
        }
    }

    private func swatch(_ p: ThemePalette) -> some View {
        let selected = p.id == selection
        return Button {
            withAnimation(.easeInOut(duration: 0.25)) { selection = p.id }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(hex: p.background))
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(Color(hex: p.bubble)).frame(width: 30, height: 9)
                        HStack {
                            Spacer()
                            Capsule().fill(Color(hex: p.accent)).frame(width: 24, height: 9)
                        }
                        Capsule().fill(Color(hex: p.bubble)).frame(width: 22, height: 9)
                    }
                    .padding(9)
                }
                .frame(height: 58)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(selected ? Color(hex: p.accent) : Color.white.opacity(0.12), lineWidth: selected ? 2.5 : 1)
                )
                Text(p.name)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.text : Theme.secondaryText)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(p.name) theme")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A short exchange in the current theme and text size.
private struct ThemePreviewChat: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let color = AppSettings.shared.accent(for: model.activeCharacter?.color ?? Theme.accent)
        VStack(spacing: 8) {
            HStack {
                AssistantBubbleBody(text: "Morning! Want the **weather** or your calendar first?")
                Spacer(minLength: 40)
            }
            HStack {
                Spacer(minLength: 40)
                UserBubbleBody(text: "Calendar please")
            }
        }
        .environment(\.characterColor, color)
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .allowsHitTesting(false)
    }
}
