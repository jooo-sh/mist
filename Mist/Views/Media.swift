import AVFoundation
import LinkPresentation
import SwiftUI

/// Title and preview image for a URL, fetched once with LinkPresentation (the same data
/// iMessage uses for rich links) and kept in memory.
@MainActor
@Observable
final class LinkMetadataStore {
    static let shared = LinkMetadataStore()

    struct Entry { var title: String?; var image: UIImage?; var blurred: UIImage?; var loaded = false }
    private(set) var entries: [URL: Entry] = [:]
    private var inFlight: Set<URL> = []

    func entry(_ url: URL) -> Entry { entries[url] ?? Entry() }

    func load(_ url: URL) {
        guard entries[url] == nil, !inFlight.contains(url) else { return }
        inFlight.insert(url)
        Task {
            let provider = LPMetadataProvider()
            provider.timeout = 12
            var e = Entry(loaded: true)
            if let meta = try? await provider.startFetchingMetadata(for: url) {
                e.title = meta.title
                if let ip = meta.imageProvider ?? meta.iconProvider {
                    e.image = await withCheckedContinuation { c in
                        ip.loadObject(ofClass: UIImage.self) { obj, _ in c.resume(returning: obj as? UIImage) }
                    }
                    if let image = e.image { e.blurred = await ImageCache.blurred(image) }
                }
            }
            entries[url] = e
            inFlight.remove(url)
        }
    }
}

struct MediaService {
    let name: String
    let color: Color
    let symbol: String

    static func detect(_ url: URL?) -> MediaService? {
        guard let host = url?.host()?.lowercased() else { return nil }
        if host.contains("spotify") { return MediaService(name: "Spotify", color: Color(hex: 0x1DB954), symbol: "music.note") }
        if host.contains("music.apple") { return MediaService(name: "Apple Music", color: Color(hex: 0xFA2D48), symbol: "music.note") }
        if host.contains("podcasts.apple") { return MediaService(name: "Podcasts", color: Color(hex: 0xB150E2), symbol: "mic.fill") }
        if host.contains("youtube") || host == "youtu.be" { return MediaService(name: "YouTube", color: Color(hex: 0xFF3B30), symbol: "play.rectangle.fill") }
        if host.contains("soundcloud") { return MediaService(name: "SoundCloud", color: Color(hex: 0xFF7700), symbol: "waveform") }
        return nil
    }
}

/// Plays a short audio preview in place. One at a time across the app.
@MainActor
@Observable
final class PreviewPlayer {
    static let shared = PreviewPlayer()
    private var player: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private(set) var playing: URL?
    private(set) var progress: Double = 0
    private var timeObserver: Any?

    func toggle(_ url: URL) {
        if playing == url { stop(); return }
        VoiceNotePlayer.shared.stop()
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let p = AVPlayer(url: url)
        player = p
        playing = url
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, let d = self.player?.currentItem?.duration.seconds, d.isFinite, d > 0 else { return }
                self.progress = t.seconds / d
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        p.play()
    }

    func stop() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil; endObserver = nil
        player?.pause()
        player = nil
        playing = nil
        progress = 0
        BackgroundKeepAlive.shared.mistAudioStopped()
    }
}

/// A song, album, podcast or video, styled like a share card from the music app:
/// artwork, blurred-artwork backdrop, service badge, and play.
struct GenMedia: View {
    @Environment(\.openURL) private var openURL
    let node: JSONValue
    private var links = LinkMetadataStore.shared
    private var player = PreviewPlayer.shared

    init(node: JSONValue) { self.node = node }

    var body: some View {
        let url = node.str("url").flatMap(URL.init(string:))
        let preview = node.str("preview").flatMap(URL.init(string:))
        let service = MediaService.detect(url)
        let meta = url.map { links.entry($0) }
        let art = node.str("artwork").flatMap(URL.init(string:))
        let (metaTitle, metaArtist) = Self.splitTitle(meta?.title, service: service)
        let title = node.str("title") ?? metaTitle ?? "Untitled"
        let subtitle = [node.str("artist") ?? metaArtist, node.str("album")].compactMap { $0 }.joined(separator: " · ")
        let isVideo = node.type == "video" || service?.name == "YouTube"
        let isPlaying = preview != nil && player.playing == preview

        VStack(alignment: .leading, spacing: 0) {
            if isVideo {
                artwork(art: art, image: meta?.image)
                    .aspectRatio(16 / 9, contentMode: .fill)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .overlay {
                        Image(systemName: "play.fill").font(.system(size: 22)).foregroundStyle(.white)
                            .frame(width: 54, height: 54).glassEffect(.regular, in: .circle)
                    }
                    .onTapGesture { if let url { openURL(url) } }
            }
            HStack(spacing: 12) {
                if !isVideo {
                    artwork(art: art, image: meta?.image)
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                    if let service {
                        HStack(spacing: 4) {
                            Image(systemName: service.symbol).font(.system(size: 9, weight: .bold))
                            Text(service.name).font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(service.color)
                        .padding(.top, 2)
                    }
                }
                Spacer(minLength: 4)
                if !isVideo {
                    Button {
                        Haptics.impact()
                        if let preview { player.toggle(preview) } else if let url { openURL(url) }
                    } label: {
                        ZStack {
                            Circle().fill(.white)
                            if isPlaying {
                                Circle().trim(from: 0, to: player.progress)
                                    .stroke(service?.color ?? Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                    .padding(1.5)
                            }
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(.black)
                                .offset(x: isPlaying ? 0 : 1.5)
                        }
                        .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .background {
            ZStack {
                Theme.bubble
                // A small pre-blurred copy; a live 40pt blur here redrew on every scroll frame.
                Group {
                    if let art {
                        CachedImage(url: art, blurred: true) { _ in Color.clear }
                    } else if let blurred = meta?.blurred {
                        Image(uiImage: blurred).resizable().scaledToFill()
                    }
                }
                .opacity(0.55)
                LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
            }
            .clipped()
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.08)))
        .contentShape(Rectangle())
        .onTapGesture { if !isVideo, let url { openURL(url) } }
        .task { if let url { links.load(url) } }
    }

    @ViewBuilder
    private func artwork(art: URL?, image: UIImage?) -> some View {
        if let art {
            CachedImage(url: art) { _ in placeholder }
        } else if let image {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.white.opacity(0.08)
            Image(systemName: "music.note").font(.title2).foregroundStyle(.white.opacity(0.4))
        }
    }

    /// Spotify page titles read "Song - song and lyrics by Artist | Spotify".
    static func splitTitle(_ raw: String?, service: MediaService?) -> (String?, String?) {
        guard var t = raw else { return (nil, nil) }
        for suffix in [" | Spotify", " - YouTube", " on Apple Music"] where t.hasSuffix(suffix) {
            t = String(t.dropLast(suffix.count))
        }
        if let r = t.range(of: " - song and lyrics by ") ?? t.range(of: " - song by ") ?? t.range(of: " - Album by ") {
            return (String(t[..<r.lowerBound]), String(t[r.upperBound...]))
        }
        if let r = t.range(of: " by "), service?.name == "Apple Music" {
            return (String(t[..<r.lowerBound]), String(t[r.upperBound...]))
        }
        return (t, nil)
    }
}

/// iMessage-style rich link for a bare URL: preview image, title, host.
struct RichLinkCard: View {
    @Environment(\.openURL) private var openURL
    let url: URL
    private var links = LinkMetadataStore.shared

    init(url: URL) { self.url = url }

    var body: some View {
        let e = links.entry(url)
        Button { openURL(url) } label: {
            VStack(alignment: .leading, spacing: 0) {
                if let img = e.image, img.size.width > 200 {
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(maxWidth: .infinity).frame(height: 150).clipped()
                }
                HStack(spacing: 10) {
                    if let img = e.image, img.size.width <= 200 {
                        Image(uiImage: img).resizable().scaledToFill()
                            .frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title ?? url.host() ?? url.absoluteString)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(2)
                        Text(url.host() ?? "").font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    if !e.loaded { ProgressView().controlSize(.small) }
                }
                .padding(12)
            }
            .frame(maxWidth: 300, alignment: .leading)
            .background(Theme.bubble)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.hairline))
        }
        .buttonStyle(.plain)
        .task { links.load(url) }
    }
}
