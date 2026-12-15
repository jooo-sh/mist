import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClearReactions = false
    @State private var cacheCleared = false
    @State private var copiedDeviceID = false

    private var settings: AppSettings { AppSettings.shared }

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            List {
                Section {
                    ThemePicker(selection: $settings.themeID)
                        .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                    ThemePreviewChat()
                        .listRowInsets(EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
                    Picker("Text size", selection: $settings.textSize) {
                        ForEach(AppSettings.TextSize.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Character colors", isOn: $settings.useCharacterColors)
                    NavigationLink {
                        AppIconPage()
                    } label: {
                        LabeledContent("App icon") {
                            Text(AppIconOption.matching(alternateIconName: UIApplication.shared.alternateIconName).title)
                        }
                    }
                } header: {
                    Text("Appearance")
                } footer: {
                    Text(settings.useCharacterColors
                         ? "Your bubbles and the send button use each character's color."
                         : "Your bubbles and the send button use the theme's accent.")
                }

                Section {
                    Picker("Reply pacing", selection: $settings.replyPacing) {
                        ForEach(AppSettings.ReplyPacing.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Haptics", isOn: $settings.haptics)
                    Toggle("Animated avatars", isOn: $settings.animateAvatars)
                } header: {
                    Text("Chat")
                } footer: {
                    Text("Pacing sets the typing pause between bubbles of a multi-part reply. Turning off animated avatars saves battery.")
                }

                charactersSection
                gatewaysSection
                NotificationSettingsSection()

                Section {
                    Button {
                        ImageCache.shared.removeAll()
                        MarkdownCache.removeAll()
                        Haptics.impact()
                        cacheCleared = true
                    } label: {
                        LabeledContent {
                            if cacheCleared { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        } label: {
                            Label("Clear image cache", systemImage: "photo.stack")
                        }
                    }
                    Button(role: .destructive) {
                        confirmClearReactions = true
                    } label: {
                        Label("Clear reactions", systemImage: "heart.slash")
                    }
                    .disabled(model.reactions.count == 0)
                } header: {
                    Text("Storage")
                } footer: {
                    Text("Reactions are only stored on this device. Chat history stays on your gateways.")
                }

                Section("About") {
                    LabeledContent("Version", value: Self.version)
                    Button {
                        UIPasteboard.general.string = model.identity.deviceId
                        Haptics.impact()
                        copiedDeviceID = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copiedDeviceID = false }
                    } label: {
                        LabeledContent("Device ID") {
                            Text(copiedDeviceID ? "Copied" : String(model.identity.deviceId.prefix(16)) + "…")
                                .font(.system(.footnote, design: .monospaced))
                        }
                    }
                    .foregroundStyle(.white)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Clear all reactions?", isPresented: $confirmClearReactions, titleVisibility: .visible) {
                Button("Clear \(model.reactions.count) reactions", role: .destructive) { model.reactions.removeAll() }
            }
            .onChange(of: settings.themeID) { Haptics.selection() }
        }
    }

    // MARK: Sections

    private var charactersSection: some View {
        Section {
            ForEach(model.characters.characters) { c in
                Button {
                    open { model.editingCharacter = c }
                } label: {
                    HStack(spacing: 12) {
                        CharacterAvatar(character: c, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.displayName).foregroundStyle(.white)
                            Text(model.profile(for: c)?.name ?? "No gateway")
                                .font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                        if model.characters.activeID == c.id {
                            Text("Active").font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
            }
            Button("Add a character", systemImage: "plus") {
                open { model.editingCharacter = model.newCharacter() }
            }
            .disabled(model.store.profiles.isEmpty)
        } header: {
            Text("Characters")
        }
    }

    private var gatewaysSection: some View {
        Section {
            ForEach(model.store.profiles) { p in
                Button {
                    open { model.editing = p }
                } label: {
                    HStack(spacing: 12) {
                        let state = model.status(ofGateway: p.id)
                        Circle().fill(state.dotColor).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).foregroundStyle(.white)
                            Text(p.url).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        }
                        Spacer()
                        Text(state.label).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            Button("Add a gateway", systemImage: "plus") {
                open { model.editing = GatewayProfile(name: "", url: "") }
            }
            if !model.store.profiles.isEmpty {
                Button {
                    model.pendingConnectors = model.activeCharacter?.gatewayID.map { ConnectorsTarget(gatewayID: $0, agentId: model.activeCharacter?.agentId) }
                        ?? ConnectorsTarget(gatewayID: model.store.profiles[0].id)
                    dismiss()
                } label: {
                    Label("Connectors", systemImage: "puzzlepiece.extension")
                }
            }
        } header: {
            Text("Gateways")
        } footer: {
            Text("Each character connects through one of these. Connectors add tools, services and skills to a gateway.")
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
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 14) {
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
                    .foregroundStyle(selected ? .white : Theme.secondaryText)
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

private struct AppIconPage: View {
    var body: some View {
        List {
            AppIconSettingsSection()
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("App icon")
        .navigationBarTitleDisplayMode(.inline)
    }
}
