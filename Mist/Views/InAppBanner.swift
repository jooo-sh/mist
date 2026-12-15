import SwiftUI
import UIKit

/// A message that arrived while the app is open, shown as Mist's own banner instead of an iOS one.
struct InAppBanner: Identifiable, Equatable {
    let id = UUID()
    let characterID: UUID
    let title: String
    let subtitle: String?
    let body: String
    let sessionKey: String?
}

/// Installs the banner window on this view's window scene. The banner lives in its own
/// passthrough window so it shows above sheets and full-screen covers too.
struct InAppBannerInstaller: UIViewRepresentable {
    let model: AppModel

    final class Probe: UIView {
        var model: AppModel?
        private var bannerWindow: BannerWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard bannerWindow == nil, let model, let scene = self.window?.windowScene else { return }
            let w = BannerWindow(windowScene: scene)
            let host = UIHostingController(rootView: InAppBannerOverlay(frameSink: w).environment(model))
            host.view.backgroundColor = .clear
            w.rootViewController = host
            w.windowLevel = .alert + 1
            w.backgroundColor = .clear
            w.isHidden = false
            bannerWindow = w
        }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.model = model
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ v: Probe, context: Context) {}
}

/// Only the banner itself takes touches; everything else falls through to the app below.
final class BannerWindow: UIWindow {
    var bannerFrame: CGRect = .zero

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard bannerFrame.contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }
}

struct InAppBannerOverlay: View {
    @Environment(AppModel.self) private var model
    let frameSink: BannerWindow
    @State private var drag: CGFloat = 0
    @State private var dismissTask: Task<Void, Never>?

    private var notifications: NotificationManager { model.notifications }

    var body: some View {
        VStack(spacing: 0) {
            if let banner = notifications.banner {
                card(banner)
                    .id(banner.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frameSink.bannerFrame = $0 }
                    .onAppear { scheduleDismiss() }
                    .onDisappear { frameSink.bannerFrame = .zero }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .animation(.spring(response: 0.42, dampingFraction: 0.82), value: notifications.banner)
        .onChange(of: notifications.banner?.id) { _, _ in
            drag = 0
            scheduleDismiss()
        }
    }

    private func card(_ banner: InAppBanner) -> some View {
        HStack(spacing: 12) {
            if let c = model.characters.character(banner.characterID) {
                CharacterAvatar(character: c, size: 42)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(banner.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    if let subtitle = banner.subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text("now")
                        .font(.caption2)
                        .foregroundStyle(Theme.secondaryText)
                }
                Text(banner.body)
                    .font(.subheadline)
                    .foregroundStyle(Theme.text.opacity(0.9))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 460)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .offset(y: min(drag, 0) + max(drag, 0) * 0.15)
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { drag = $0.translation.height; dismissTask?.cancel() }
                .onEnded { v in
                    if v.translation.height < -24 || v.predictedEndTranslation.height < -60 {
                        notifications.dismissBanner()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { drag = 0 }
                        scheduleDismiss()
                    }
                }
        )
        .onTapGesture {
            notifications.dismissBanner()
            notifications.openConversation(characterID: banner.characterID, sessionKey: banner.sessionKey)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the conversation")
    }

    private func scheduleDismiss() {
        dismissTask?.cancel()
        let id = notifications.banner?.id
        dismissTask = Task {
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled, notifications.banner?.id == id else { return }
            notifications.dismissBanner()
        }
    }
}
