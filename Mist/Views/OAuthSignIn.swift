import SwiftUI
import WebKit

struct SignInTarget: Identifiable {
    let server: String
    let displayName: String
    var id: String { server }
}

/// Signs the gateway in to an OAuth MCP server. The provider usually redirects to a callback
/// address only the gateway host can load, so the page opens in-app and Mist catches that
/// redirect and passes it to the gateway. If the provider refuses embedded browsers, Safari plus
/// pasting the final address does the same thing.
struct OAuthSignInView: View {
    let store: ConnectorStore
    let target: SignInTarget
    var onFinished: () -> Void

    private var dismiss = SheetDismiss()
    @Environment(\.openURL) private var openURL

    enum Phase { case starting, browsing(URL, prefix: String?, capture: Bool), finishing, done, failed(String) }
    @State private var phase: Phase = .starting
    @State private var pasteMode = false
    @State private var pasted = ""
    @State private var showingMore = false

    init(store: ConnectorStore, target: SignInTarget, onFinished: @escaping () -> Void) {
        self.store = store
        self.target = target
        self.onFinished = onFinished
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .background(Theme.background.ignoresSafeArea())
            .optionsSheet(isPresented: $showingMore) {
                if case .browsing(let url, _, _) = phase {
                    KitAction("Open in Safari instead", systemImage: "safari") {
                        pasteMode = true
                        openURL(url)
                    }
                }
            }
            .task { await start() }
            .interactiveDismissDisabled(isBusy)
    }

    /// Cancel/Done has to run `close()` (which reports a finished sign-in), so it sits over the
    /// header's leading slot instead of using the header's own cancel button.
    private var header: some View {
        KitHeader(title: "Sign in to \(target.displayName)", leading: .none) {
            if case .browsing = phase {
                GlassIconButton(systemName: "ellipsis") { showingMore = true }
            }
        }
        .overlay(alignment: .leading) {
            KitGlassButton(isDone ? "Done" : "Cancel") { close() }
                .padding(.leading, 16)
                .padding(.top, 2)
        }
    }

    private var isDone: Bool { if case .done = phase { true } else { false } }
    private var isBusy: Bool { if case .finishing = phase { true } else { false } }

    @ViewBuilder private var content: some View {
        switch phase {
        case .starting:
            status(icon: nil, title: "Starting sign-in…", text: "Asking the gateway for a sign-in link.")
        case let .browsing(url, prefix, capture):
            if pasteMode {
                pasteFallback(capture: capture)
            } else {
                VStack(spacing: 0) {
                    OAuthWebView(url: url, redirectPrefix: capture ? prefix : nil) { callback in
                        Task { await finish(callback) }
                    }
                    if !capture {
                        Text("Finish in the page above. Mist checks with the gateway when you're done.")
                            .font(.caption).foregroundStyle(Theme.secondaryText).padding(10)
                    }
                }
                .task(id: capture) { if !capture { await pollUntilAuthorized() } }
            }
        case .finishing:
            status(icon: nil, title: "Finishing…", text: "Handing the sign-in to your gateway.")
        case .done:
            status(icon: "checkmark.circle.fill", title: "Connected", text: "\(target.displayName) is signed in on your gateway. Agents can use it from their next message.")
        case .failed(let message):
            VStack(spacing: 14) {
                status(icon: "exclamationmark.triangle.fill", title: "Sign-in didn't finish", text: message)
                KitPillButton("Try again") { Task { await start() } }
            }
        }
    }

    private func pasteFallback(capture: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                WhereToFind(steps: capture
                    ? ["Sign in and approve access in Safari.",
                       "Safari then tries to open an address on your gateway and shows an error page. That's expected.",
                       "Tap the address bar, copy the whole address, come back here and paste it."]
                    : ["Sign in and approve access in Safari.",
                       "When the page says you're connected, come back and tap Check."],
                    title: "Finish in Safari")
                if capture {
                    ConnectorFieldInput(field: ConnectorField(
                        id: "callback", label: "Final address from Safari", kind: .url, placeholder: "http://127.0.0.1:…/callback?code=…"),
                        value: $pasted)
                    KitPrimaryButton("Finish sign-in") { Task { await finish(pasted.trimmingCharacters(in: .whitespacesAndNewlines)) } }
                        .disabled(!pasted.contains("code=") && !pasted.contains("error="))
                } else {
                    KitPrimaryButton("Check") { Task { await checkOnce() } }
                }
            }
            .padding(16)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private func status(icon: String?, title: String, text: String) -> some View {
        VStack(spacing: 14) {
            Spacer()
            if let icon {
                Image(systemName: icon).font(.system(size: 44))
                    .foregroundStyle(icon.hasPrefix("checkmark") ? .green : .orange)
            } else {
                ProgressView().tint(Theme.secondaryText)
            }
            Text(title).font(.title3.bold()).foregroundStyle(Theme.text)
            Text(text).font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            Spacer(); Spacer()
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
    }

    private func start() async {
        phase = .starting
        pasteMode = false
        pasted = ""
        do {
            switch try await store.startSignIn(target.server) {
            case .done:
                await store.refreshAuth()
                phase = .done
            case let .browser(url, prefix, capture):
                // Without a known callback prefix the redirect can't be caught; fall back to pasting.
                if capture && prefix == nil { pasteMode = true }
                phase = .browsing(url, prefix: prefix, capture: capture)
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func finish(_ callback: String) async {
        phase = .finishing
        do {
            try await store.finishSignIn(target.server, callbackURL: callback)
            phase = .done
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func pollUntilAuthorized() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            if await checkOnce(quiet: true) { return }
        }
    }

    @discardableResult
    private func checkOnce(quiet: Bool = false) async -> Bool {
        await store.refreshAuth()
        if store.servers.first(where: { $0.name == target.server })?.authState == "authorized" {
            phase = .done
            return true
        }
        if !quiet { phase = .failed("The gateway doesn't see a signed-in account yet. Finish the sign-in page, then check again.") }
        return false
    }

    private func close() {
        let finished = isDone
        dismiss()
        if finished { onFinished() }
    }
}

/// Loads the provider's sign-in page and reports the first navigation to the callback address
/// instead of loading it.
private struct OAuthWebView: UIViewRepresentable {
    let url: URL
    let redirectPrefix: String?
    let onCallback: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(prefix: redirectPrefix, onCallback: onCallback) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let prefix: String?
        let onCallback: (String) -> Void
        private var fired = false

        init(prefix: String?, onCallback: @escaping (String) -> Void) {
            self.prefix = prefix
            self.onCallback = onCallback
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if let prefix, let target = action.request.url?.absoluteString, target.hasPrefix(prefix) {
                decisionHandler(.cancel)
                if !fired { fired = true; onCallback(target) }
                return
            }
            decisionHandler(.allow)
        }
    }
}
