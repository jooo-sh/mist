import ImageIO
import SwiftUI
import UIKit

// MARK: - Sent images

/// Full copies of images the user just sent, so their bubbles show at once and don't reload
/// when history swaps in the server's copy (matched by byte count, which the gateway reports).
@MainActor
@Observable
final class SentImages {
    static let shared = SentImages()

    private var byID: [UUID: UIImage] = [:]
    private var bySize: [Int: UIImage] = [:]
    @ObservationIgnored private var order: [(id: UUID, size: Int)] = []
    private let limit = 24

    func add(_ a: PendingAttachment) {
        let id = a.id, data = a.data
        Task {
            let image = await Task.detached(priority: .userInitiated) { Self.decode(data, maxPixels: 2400) }.value
            guard let image else { return }
            byID[id] = image
            bySize[data.count] = image
            order.append((id, data.count))
            while order.count > limit {
                let old = order.removeFirst()
                byID[old.id] = nil
                bySize[old.size] = nil
            }
        }
    }

    func image(for ref: ImageRef) -> UIImage? {
        if let id = ref.localID, let img = byID[id] { return img }
        if let size = ref.sizeBytes, let img = bySize[size] { return img }
        return nil
    }

    private nonisolated static func decode(_ data: Data, maxPixels: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Bubbles

/// Opens the full-screen image viewer. Always equal, so swapping in a fresh closure doesn't
/// redraw every photo in the chat.
struct OpenChatImageAction: Equatable {
    var action: (UIImage, String) -> Void = { _, _ in }
    func callAsFunction(_ image: UIImage, _ caption: String) { action(image, caption) }
    static func == (a: Self, b: Self) -> Bool { true }
}

extension EnvironmentValues {
    @Entry var openChatImage = OpenChatImageAction()
}

/// One message's photos, Telegram style: a single photo keeps its shape, several form a grid.
struct ChatImageGroup: View {
    let images: [(id: String, ref: ImageRef)]
    var maxWidth: CGFloat = 260

    var body: some View {
        if images.count == 1, let only = images.first {
            let size = fitted(only.ref)
            ChatImageTile(ref: only.ref, corner: 18)
                .frame(width: size.width, height: size.height)
        } else {
            let gap: CGFloat = 3
            let side = (maxWidth - gap) / 2
            let rows = stride(from: 0, to: images.count, by: 2).map { Array(images[$0..<min($0 + 2, images.count)]) }
            VStack(spacing: gap) {
                ForEach(rows.indices, id: \.self) { r in
                    HStack(spacing: gap) {
                        ForEach(rows[r], id: \.id) { item in
                            // A lone last photo spans the row.
                            ChatImageTile(ref: item.ref, corner: 0)
                                .frame(width: rows[r].count == 1 ? maxWidth : side, height: side)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func fitted(_ ref: ImageRef) -> CGSize {
        let maxHeight: CGFloat = 340
        let ratio = min(max(ref.aspectRatio ?? SentImages.shared.image(for: ref).map { $0.size.width / max($0.size.height, 1) } ?? 1, 0.45), 2.6)
        var w = maxWidth, h = maxWidth / ratio
        if h > maxHeight { h = maxHeight; w = h * ratio }
        return CGSize(width: max(w, 120), height: h)
    }
}

struct ChatImageTile: View {
    let ref: ImageRef
    var corner: CGFloat
    @Environment(\.gatewayConnection) private var connection
    @Environment(\.openChatImage) private var openImage

    private var remoteURL: URL? { ChatImageSource.url(for: ref.source, connection: connection) }

    var body: some View {
        let local = SentImages.shared.image(for: ref)
        let url = local == nil ? remoteURL : nil
        let entry = url.map { ImageCache.shared.entry($0) }
        let image = local ?? entry?.image

        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if entry?.failed == true || (local == nil && url == nil) {
                    VStack(spacing: 6) {
                        Image(systemName: "photo").font(.title2)
                        Text(ref.caption).font(.caption2).lineLimit(1)
                    }
                    .foregroundStyle(Theme.secondaryText)
                    .padding(8)
                } else {
                    ProgressView().tint(Theme.secondaryText)
                }
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .onTapGesture { if let image { openImage(image, ref.caption) } }
            .contextMenu {
                if let image {
                    Button { UIPasteboard.general.image = image } label: { Label("Copy", systemImage: "doc.on.doc") }
                    ShareLink(item: Image(uiImage: image), preview: SharePreview(ref.caption, image: Image(uiImage: image))) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .task(id: url) {
                if let url { await ImageCache.shared.load(url, authToken: ChatImageSource.token(for: url, connection: connection)) }
            }
            .accessibilityLabel(ref.caption)
            .accessibilityAddTraits(.isImage)
    }
}

enum ChatImageSource {
    /// Turns a history image source into a fetchable URL. Stored attachments (`media://inbound/…`)
    /// are served by the gateway's `/__openclaw__/assistant-media` route.
    @MainActor static func url(for source: String?, connection: GatewayConnection?) -> URL? {
        guard let source = source?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else { return nil }
        if source.hasPrefix("http://") || source.hasPrefix("https://") { return URL(string: source) }
        guard let base = connection?.profile.httpBaseURL else { return nil }
        if source.hasPrefix("media://") {
            var c = URLComponents(url: base, resolvingAgainstBaseURL: false)
            c?.path = "/__openclaw__/assistant-media"
            c?.queryItems = [URLQueryItem(name: "source", value: source)]
            return c?.url
        }
        if source.hasPrefix("/") { return URL(string: source, relativeTo: base)?.absoluteURL }
        return nil
    }

    /// The gateway token, only for URLs on the gateway itself.
    @MainActor static func token(for url: URL, connection: GatewayConnection?) -> String? {
        guard let connection, url.host() == connection.profile.httpBaseURL?.host() else { return nil }
        return connection.profile.token
    }
}

// MARK: - Viewer

struct ImageViewerItem: Identifiable {
    let id = UUID()
    let image: UIImage
    let caption: String
}

/// Full-screen photo: pinch or double-tap to zoom, drag down (or Esc) to close.
struct ImageViewer: View {
    let item: ImageViewerItem
    var onClose: () -> Void

    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var basePan: CGSize = .zero
    @State private var dismissDrag: CGSize = .zero
    @State private var chrome = true

    private var dismissProgress: CGFloat { min(abs(dismissDrag.height) / 300, 1) }

    var body: some View {
        ZStack {
            Color.black.opacity(1 - dismissProgress * 0.7).ignoresSafeArea()

            Image(uiImage: item.image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(scale > 1 ? pan : dismissDrag)
                .scaleEffect(1 - dismissProgress * 0.15)
                .ignoresSafeArea()
                .gesture(zoom.simultaneously(with: drag))
                .onTapGesture(count: 2) { toggleZoom() }
                .onTapGesture { withAnimation(.easeOut(duration: 0.18)) { chrome.toggle() } }
                .accessibilityLabel(item.caption)

            if chrome {
                VStack {
                    HStack {
                        GlassIconButton(systemName: "xmark", action: onClose)
                            .accessibilityLabel("Close")
                        Spacer()
                        ShareLink(item: Image(uiImage: item.image), preview: SharePreview(item.caption, image: Image(uiImage: item.image))) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("Share")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    Spacer()
                }
                .opacity(1 - dismissProgress)
                .transition(.opacity)
            }

            // Esc closes on Mac (and with a hardware keyboard).
            Button("", action: onClose)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .allowsHitTesting(false)
        }
        .statusBarHidden()
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { v in scale = min(max(baseScale * v.magnification, 1), 6) }
            .onEnded { _ in
                baseScale = scale
                if scale <= 1.01 { withAnimation(.snappy) { resetZoom() } }
            }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                if scale > 1 {
                    pan = CGSize(width: basePan.width + v.translation.width, height: basePan.height + v.translation.height)
                } else {
                    dismissDrag = v.translation
                }
            }
            .onEnded { v in
                if scale > 1 {
                    basePan = pan
                } else if abs(v.translation.height) > 120 || abs(v.predictedEndTranslation.height) > 400 {
                    onClose()
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { dismissDrag = .zero }
                }
            }
    }

    private func toggleZoom() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            if scale > 1 { resetZoom() } else { scale = 2.5; baseScale = 2.5 }
        }
    }

    private func resetZoom() {
        scale = 1; baseScale = 1; pan = .zero; basePan = .zero
    }
}
