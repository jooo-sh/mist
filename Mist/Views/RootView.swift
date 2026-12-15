import SwiftUI

/// Chat screen that slides aside to reveal the drawer underneath.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var showingSplash = true
    @State private var splashMinElapsed = false

    var body: some View {
        @Bindable var model = model
        DrawerSlideContainer(isOpen: $model.drawerOpen, drawer: DrawerView(), main: main)
        .sheet(item: $model.editing, onDismiss: { model.presentPendingAgentSetup() }) { profile in
            GatewayEditor(profile: profile)
        }
        .sheet(item: $model.agentSetup) { target in
            AgentSetupView(gatewayID: target.gatewayID)
        }
        .sheet(item: $model.editingCharacter) { c in
            ContactEditor(character: c)
        }
        .fullScreenCover(isPresented: $model.showingContact) {
            if let id = model.characters.activeID { ProfileView(characterID: id) }
        }
        .sheet(isPresented: $model.showingSettings, onDismiss: {
            if let t = model.pendingConnectors { model.pendingConnectors = nil; model.connectors = t }
        }) {
            SettingsView()
        }
        .sheet(item: $model.connectors) { target in
            ConnectorsView(target: target)
        }
        .overlay {
            if showingSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .task {
            #if DEBUG
            if ComponentGallery.enabled {
                showingSplash = false
                return
            }
            #endif
            try? await Task.sleep(for: .milliseconds(300))
            splashMinElapsed = true
            if splashReady {
                dismissSplash()
                return
            }
            // Never trap the user on the splash screen if the gateway is slow or unreachable.
            try? await Task.sleep(for: .seconds(2.2))
            dismissSplash()
        }
        .onChange(of: splashReady) { _, ready in
            if ready && splashMinElapsed {
                dismissSplash()
            }
        }
        .tint(Theme.accent)
        .animation(.easeInOut(duration: 0.25), value: AppSettings.shared.themeID)
    }

    private var splashReady: Bool {
        guard let chat = model.activeChat else { return true }
        if chat.hasBootstrapped { return true }
        switch chat.connection.state {
        case .pairing, .failed: return true
        default: return false
        }
    }

    private func dismissSplash() {
        guard showingSplash else { return }
        withAnimation(.easeOut(duration: 0.28)) {
            showingSplash = false
        }
    }

    @ViewBuilder
    private var main: some View {
        #if DEBUG
        if ComponentGallery.enabled { ComponentGallery() } else { chatOrWelcome }
        #else
        chatOrWelcome
        #endif
    }

    @ViewBuilder
    private var chatOrWelcome: some View {
        if let c = model.activeCharacter, let chat = model.activeChat {
            ChatScreen(chat: chat, character: c)
                // Fresh scroll position and draft per character instead of reusing the last one's.
                .id(c.id)
        } else {
            WelcomeView()
        }
    }
}

/// Isolates high-frequency drag state from RootView so swiping doesn't re-evaluate
/// the drawer or chat view trees on every frame.
private struct DrawerSlideContainer<Drawer: View, Main: View>: View {
    @Binding var isOpen: Bool
    let drawer: Drawer
    let main: Main

    private enum DragAxis { case horizontal, vertical }

    @State private var dragX: CGFloat = 0
    @State private var dragStartX: CGFloat = 0
    @State private var dragAxis: DragAxis?
    /// True once the drawer has finished opening. Its avatars only animate then, so they never
    /// compete with the slide itself.
    @State private var settled = false
    @GestureState private var isDragging = false

    private static var spring: Animation { .spring(response: 0.36, dampingFraction: 0.88) }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width * 0.84
            let base: CGFloat = isOpen ? width : 0
            let offset = min(max(base + dragX, 0), width)
            let progress = width > 0 ? Double(offset / width) : 0

            ZStack(alignment: .leading) {
                Theme.background.ignoresSafeArea()

                drawer
                    .frame(width: width)
                    .offset(x: -width * 0.14 * (1 - progress))
                    .overlay {
                        Color.black.opacity(0.45 * (1 - progress))
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                    .allowsHitTesting(isOpen)
                    .accessibilityHidden(!isOpen)
                    .environment(\.pauseAvatarAnimation, !(isOpen && settled && dragAxis != .horizontal))

                main
                    .frame(width: geo.size.width)
                    .background(Theme.background.ignoresSafeArea())
                    .overlay {
                        Color.black.opacity(0.35 * progress)
                            .ignoresSafeArea()
                            .allowsHitTesting(isOpen)
                            .onTapGesture {
                                withAnimation(Self.spring) { isOpen = false }
                            }
                    }
                    .overlay(alignment: .leading) {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.42 * progress)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 24)
                        .ignoresSafeArea()
                        .offset(x: -24)
                        .allowsHitTesting(false)
                    }
                    .offset(x: offset)
            }
            .gesture(
                DragGesture(minimumDistance: 12, coordinateSpace: .local)
                    .updating($isDragging) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if dragAxis == nil {
                            guard abs(dx) > 6 || abs(dy) > 6 else { return }
                            if abs(dx) > abs(dy) * 1.15 {
                                // Ignore pulling further left when closed or further right when open.
                                if (!isOpen && dx < 0) || (isOpen && dx > 0) {
                                    dragAxis = .vertical
                                    return
                                }
                                dragAxis = .horizontal
                                dragStartX = dx
                                if !isOpen {
                                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                }
                            } else {
                                dragAxis = .vertical
                            }
                        }
                        guard dragAxis == .horizontal else { return }
                        dragX = dx - dragStartX
                    }
                    .onEnded { value in
                        let wasHorizontal = dragAxis == .horizontal
                        let startOffset = dragStartX
                        dragAxis = nil
                        dragStartX = 0
                        guard wasHorizontal else {
                            if dragX != 0 {
                                withAnimation(Self.spring) { dragX = 0 }
                            }
                            return
                        }
                        let projected = base + (value.predictedEndTranslation.width - startOffset)
                        let shouldOpen = projected > width / 2
                        withAnimation(Self.spring) {
                            isOpen = shouldOpen
                            dragX = 0
                        }
                    }
            )
            .task(id: isOpen) {
                settled = false
                guard isOpen else { return }
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled { settled = true }
            }
            .onChange(of: isDragging) { _, dragging in
                guard !dragging else { return }
                // Handles system-cancelled gestures where onEnded never fires, without racing onEnded.
                Task { @MainActor in
                    guard !isDragging, dragAxis != nil || dragX != 0 else { return }
                    dragAxis = nil
                    dragStartX = 0
                    withAnimation(Self.spring) { dragX = 0 }
                }
            }
        }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            if let c = model.activeCharacter {
                // The character's gateway was removed.
                CharacterAvatar(character: c, size: 110)
                Text(c.displayName).font(.largeTitle.bold())
                message("\(c.displayName) isn't connected to a gateway. Pick one in their contact settings.")
                primary("Edit \(c.displayName)") { model.editingCharacter = c }
            } else if !model.store.profiles.isEmpty {
                MistAvatar(size: 110, active: true)
                Text("No characters").font(.largeTitle.bold())
                message("Pick the agents on your gateway you want to chat with.")
                primary("Add agents") { model.agentSetup = AgentSetupTarget(gatewayID: model.store.profiles[0].id) }
            } else {
                MistAvatar(size: 110, active: true)
                Text("Mist").font(.largeTitle.bold())
                message("Connect an OpenClaw gateway on your tailnet to start chatting.")
                primary("Add a gateway") { model.editing = GatewayProfile(name: "", url: "") }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }

    private func message(_ t: String) -> some View {
        Text(t).multilineTextAlignment(.center).foregroundStyle(Theme.secondaryText).padding(.horizontal, 40)
    }

    private func primary(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title).font(.headline).padding(.horizontal, 24).padding(.vertical, 14)
        }
        .buttonStyle(.glassProminent)
    }
}
