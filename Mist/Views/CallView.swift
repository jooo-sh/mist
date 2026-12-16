import SwiftUI

/// Full-screen voice call with one character. The conversation itself stays in the chat.
struct CallView: View {
    let chat: GatewayChat
    let character: Character
    @State private var session: CallSession
    @State private var typing = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(chat: GatewayChat, character: Character) {
        self.chat = chat
        self.character = character
        _session = State(initialValue: CallSession(chat: chat, characterID: character.id))
    }

    private var accent: Color { AppSettings.shared.accent(for: character.color) }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            RadialGradient(colors: [character.color.opacity(0.18 + Double(session.level) * 0.25), .clear],
                           center: .center, startRadius: 20, endRadius: 420)
                .ignoresSafeArea()
                .animation(.easeOut(duration: 0.12), value: session.level)

            VStack(spacing: 0) {
                header
                Spacer(minLength: 20)
                avatar
                Spacer(minLength: 20)
                captionView
                if typing || session.isMuted { typeField.padding(.bottom, 14) }
                controls
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
        .environment(\.characterColor, accent)
        .animation(.snappy, value: typing || session.isMuted)
        .task { await session.start() }
        .onChange(of: chat.liveBubbles.count) { session.sync() }
        .onChange(of: chat.messages.last?.id) { session.sync() }
        .onChange(of: chat.isRunning) { session.sync() }
        .onChange(of: chat.runId) { session.sync() }
        .onChange(of: session.phase) { _, phase in
            guard case .ended(let reason) = phase else { return }
            Task {
                if reason != nil { try? await Task.sleep(for: .seconds(2.5)) }
                dismiss()
            }
        }
        .onDisappear { session.end() }
    }

    private var header: some View {
        VStack(spacing: 10) {
            Text(character.displayName)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(statusText)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
                .contentTransition(.opacity)
                .animation(.snappy, value: statusText)
            Button {
                Haptics.selection()
                session.toggleVoice()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: session.voice == .device ? "iphone" : "server.rack")
                        .font(.system(size: 11, weight: .semibold))
                    Text(session.voice == .device ? "On-device voice" : "Gateway voice")
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Voice: \(session.voice == .device ? "on device" : "gateway"). Tap to switch.")
            if let notice = session.notice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
        }
        .padding(.top, 24)
    }

    private var statusText: String {
        switch session.phase {
        case .preparing(let s): s
        case .listening: session.isMuted ? "Muted · type to talk" : "Listening…"
        case .thinking: "Thinking…"
        case .speaking: "Speaking…"
        case .ended(let reason): reason ?? "Call ended"
        }
    }

    private var avatar: some View {
        let level = CGFloat(session.level)
        let talking = session.phase == .speaking || session.phase == .listening
        return ZStack {
            ForEach(0..<3) { i in
                Circle()
                    .stroke(character.color.opacity(0.35 - Double(i) * 0.1), lineWidth: 2)
                    .frame(width: 190, height: 190)
                    .scaleEffect(1 + level * (0.25 + CGFloat(i) * 0.18))
                    .opacity(talking ? 1 : 0.3)
            }
            CharacterAvatar(character: character, size: 190, active: session.phase == .speaking || session.phase == .thinking)
                .scaleEffect(1 + level * 0.08)
        }
        .animation(.easeOut(duration: 0.12), value: session.level)
        .frame(height: 320)
        .accessibilityHidden(true)
    }

    private var captionView: some View {
        Text(session.caption)
            .font(.system(size: 17))
            .foregroundStyle(session.phase == .speaking ? Theme.text : Theme.secondaryText)
            .multilineTextAlignment(.center)
            .lineLimit(4)
            .frame(maxWidth: 520, minHeight: 90, alignment: .top)
            .animation(.easeOut(duration: 0.2), value: session.caption)
    }

    private var typeField: some View {
        HStack(spacing: 8) {
            TextField("", text: $draft, prompt: Text("Type a message").foregroundStyle(Theme.secondaryText.opacity(0.8)))
                .textFieldStyle(.plain)
                .foregroundStyle(Theme.text)
                .focused($fieldFocused)
                .submitLabel(.send)
                .onSubmit(sendDraft)
                .padding(.leading, 16)
            Button(action: sendDraft) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.accentText)
                    .frame(width: 34, height: 34)
                    .background(accent, in: Circle())
            }
            .buttonStyle(.plain)
            .opacity(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
            .padding(.trailing, 6)
        }
        .frame(height: 46)
        .frame(maxWidth: 520)
        .glassEffect(.regular.interactive(), in: .capsule)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var controls: some View {
        HStack(spacing: 18) {
            CallButton(systemName: session.isMuted ? "mic.slash.fill" : "mic.fill", on: session.isMuted,
                       label: session.isMuted ? "Unmute" : "Mute") {
                session.toggleMute()
                if session.isMuted { fieldFocused = true }
            }
            CallButton(systemName: "keyboard", on: typing, label: typing ? "Hide keyboard" : "Type") {
                typing.toggle()
                fieldFocused = typing
            }
            #if !targetEnvironment(macCatalyst)
            CallButton(systemName: session.speakerOn ? "speaker.wave.3.fill" : "speaker.fill", on: session.speakerOn,
                       label: session.speakerOn ? "Speaker off" : "Speaker on") {
                session.toggleSpeaker()
            }
            #endif
            CallButton(systemName: "phone.down.fill", tint: Theme.danger, label: "End call") {
                session.end()
                dismiss()
            }
        }
        .disabled(!session.isActive && !isPreparing)
    }

    private var isPreparing: Bool {
        if case .preparing = session.phase { true } else { false }
    }

    private func sendDraft() {
        session.sendTyped(draft)
        draft = ""
    }
}

/// Round Liquid Glass call control; `on` fills it white like the system call screen.
private struct CallButton: View {
    let systemName: String
    var on = false
    var tint: Color?
    let label: String
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.impact(.light)
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(on ? Color.black : .white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 68, height: 68)
        }
        .buttonStyle(.plain)
        .glassEffect(tint.map { .regular.tint($0).interactive() } ?? (on ? .regular.tint(.white).interactive() : .regular.interactive()),
                     in: .circle)
        .accessibilityLabel(label)
    }
}
