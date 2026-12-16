import CoreImage
import MarkdownUI
import SwiftUI
import UIKit

/// Holds a value type in an `NSCache`.
private final class Box<T> {
    let value: T
    init(_ value: T) { self.value = value }
}

// MARK: - Reply segments

extension ReplySegmenter {
    private static let cache: NSCache<NSString, Box<[ReplySegment]>> = {
        let c = NSCache<NSString, Box<[ReplySegment]>>()
        c.countLimit = 600
        return c
    }()

    /// `split`, remembered per text so scrolling a row back into view doesn't re-scan it.
    @MainActor
    static func cachedSplit(_ text: String, baseID: String) -> [ReplySegment] {
        let key = "\(baseID)\u{1}\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let segments = split(text, baseID: baseID)
        cache.setObject(Box(segments), forKey: key)
        return segments
    }
}

// MARK: - Markdown

/// Parsed bubble text. One-line replies with only inline formatting render as a native
/// `Text`; everything else is parsed once by MarkdownUI and reused.
@MainActor
enum MarkdownCache {
    enum Rendered {
        case inline(AttributedString)
        case blocks(MarkdownContent)
    }

    private static let cache: NSCache<NSString, Box<Rendered>> = {
        let c = NSCache<NSString, Box<Rendered>>()
        c.countLimit = 600
        return c
    }()

    static func removeAll() { cache.removeAllObjects() }

    static func render(_ text: String) -> Rendered {
        // Inline runs bake in the accent and text size, so those are part of the key.
        let key = "\(AppSettings.shared.themeID)|\(Theme.chatFontSize)|\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let rendered: Rendered
        if let math = MathMarkdown.prepare(text) {
            rendered = .blocks(MarkdownContent(math))
        } else {
            rendered = inline(text).map(Rendered.inline) ?? .blocks(MarkdownContent(text))
        }
        cache.setObject(Box(rendered), forKey: key)
        return rendered
    }

    /// Matches `Theme.markdown`: 16pt white text, semibold strong, accent links, tinted code.
    private static func inline(_ text: String) -> AttributedString? {
        guard isInlineOnly(text),
              var s = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return nil }
        for run in Array(s.runs) {
            let intent = run.inlinePresentationIntent ?? []
            let code = intent.contains(.code)
            let size = Theme.chatFontSize
            var font = Font.system(size: code ? size - 2 : size,
                                   weight: intent.contains(.stronglyEmphasized) ? .semibold : .regular,
                                   design: code ? .monospaced : .default)
            if intent.contains(.emphasized) { font = font.italic() }
            s[run.range].font = font
            if code { s[run.range].backgroundColor = Color.white.opacity(0.08) }
            if intent.contains(.strikethrough) { s[run.range].strikethroughStyle = .single }
            if run.link != nil { s[run.range].foregroundColor = Theme.accent }
        }
        return s
    }

    /// Single-line text with no block syntax, and nothing MarkdownUI would autolink or treat as HTML.
    private static func isInlineOnly(_ text: String) -> Bool {
        if text.contains(where: \.isNewline) { return false }
        for marker in ["://", "www.", "@", "<", "&", "!["] where text.contains(marker) { return false }
        let t = text.drop { $0 == " " }
        if t.count != text.count && text.count - t.count >= 4 { return false }
        guard let first = t.first else { return false }
        if "#>|-*+=_~`".contains(first) { return false }
        // An ordered-list marker (`^\d+[.)](\s|$)`).
        let afterDigits = t.drop { $0.isASCII && $0.isNumber }
        if afterDigits.startIndex != t.startIndex, let c = afterDigits.first, c == "." || c == ")",
           afterDigits.dropFirst().first?.isWhitespace ?? true { return false }
        return true
    }
}

// MARK: - Images

/// In-memory image cache for remote artwork, so rows scrolled back into view don't refetch
/// and pop in. Each URL gets its own observable entry, so a load only redraws its own views.
@MainActor
final class ImageCache {
    static let shared = ImageCache()

    @Observable
    final class Entry {
        var image: UIImage?
        var blurred: UIImage?
        var failed = false
        @ObservationIgnored fileprivate var loading = false
        @ObservationIgnored fileprivate var blurring = false
    }

    private let entries: NSCache<NSURL, Entry> = {
        let c = NSCache<NSURL, Entry>()
        c.countLimit = 300
        return c
    }()

    /// Drops every cached image; views refetch what they still show.
    func removeAll() {
        entries.removeAllObjects()
        URLCache.shared.removeAllCachedResponses()
    }

    func entry(_ url: URL) -> Entry {
        if let e = entries.object(forKey: url as NSURL) { return e }
        let e = Entry()
        entries.setObject(e, forKey: url as NSURL)
        return e
    }

    /// `authToken` is sent as a bearer token, for images served by the gateway.
    func load(_ url: URL, blurred wantsBlur: Bool = false, authToken: String? = nil) async {
        let e = entry(url)
        if e.image == nil, !e.failed, !e.loading {
            e.loading = true
            let image = await Self.fetch(url, authToken: authToken)
            e.loading = false
            e.image = image
            e.failed = image == nil
        }
        if wantsBlur, e.blurred == nil, !e.blurring, let image = e.image {
            e.blurring = true
            e.blurred = await Self.blurred(image)
            e.blurring = false
        }
    }

    private nonisolated static func fetch(_ url: URL, authToken: String? = nil) async -> UIImage? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        if let authToken { req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization") }
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return nil }
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        return await Task.detached(priority: .userInitiated) {
            await UIImage(data: data)?.byPreparingForDisplay()
        }.value
    }

    /// A small, pre-blurred copy for card backdrops. Rendering a live `.blur` behind every card
    /// costs a full-size Gaussian pass on each frame while the list scrolls.
    nonisolated static func blurred(_ image: UIImage) async -> UIImage? {
        await Task.detached(priority: .utility) { () -> UIImage? in
            let side: CGFloat = 72
            let scale = side / max(image.size.width, image.size.height, 1)
            let size = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            guard let input = CIImage(image: small) else { return small }
            let blur = input.clampedToExtent().applyingGaussianBlur(sigma: 5).cropped(to: input.extent)
            guard let cg = context.createCGImage(blur, from: input.extent) else { return small }
            return UIImage(cgImage: cg)
        }.value
    }

    private nonisolated static let context = CIContext()
}

/// `AsyncImage` replacement backed by `ImageCache`.
struct CachedImage<Placeholder: View>: View {
    let url: URL?
    /// Show the small pre-blurred copy instead of the image itself.
    var blurred = false
    @ViewBuilder var placeholder: (_ failed: Bool) -> Placeholder

    var body: some View {
        if let url {
            let e = ImageCache.shared.entry(url)
            Group {
                if let img = blurred ? e.blurred : e.image {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    placeholder(e.failed)
                }
            }
            .task(id: url) { await ImageCache.shared.load(url, blurred: blurred) }
        } else {
            placeholder(true)
        }
    }
}
