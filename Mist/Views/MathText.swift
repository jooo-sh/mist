import MarkdownUI
import SwiftMath
import SwiftUI
import UIKit

// LaTeX in replies: `$…$` and `\(…\)` inline, `$$…$$` and `\[…\]` display. Formulas are
// typeset natively by SwiftMath and handed to MarkdownUI as `mistmath://` images, so they
// work inside paragraphs, lists and tables. Anything that doesn't parse stays as plain text.

// MARK: - Rewriting

enum MathMarkdown {
    /// `text` with every valid formula swapped for an image reference, or nil if it has none.
    @MainActor
    static func prepare(_ text: String) -> String? {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return nil }
        let c = Array(text)
        let n = c.count
        var out = ""
        var found = false
        var i = 0
        var atLineStart = true
        var fence: String?

        func indexOf(_ pattern: String, from start: Int, escapes: Bool = true) -> Int? {
            let p = Array(pattern)
            var j = start
            while j + p.count <= n {
                if escapes && c[j] == "\\" && p.first != "\\" { j += 2; continue }
                if Array(c[j..<j + p.count]) == p { return j }
                j += 1
            }
            return nil
        }

        /// Appends the formula if it renders; returns false to leave the source as text.
        func emit(_ latex: String, display: Bool, endingAt end: Int) -> Bool {
            let src = latex.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !src.isEmpty, MathRenderer.render(src, display: display) != nil else { return false }
            let ref = "![](\(MathURL.make(src, display: display)))"
            // Display math on its own lines becomes its own paragraph, so it renders as a block.
            let lineStart = out.lastIndex(of: "\n").map { out.index(after: $0) } ?? out.startIndex
            let indent = out[lineStart...]
            var rest = end
            while rest < n, c[rest] == " " || c[rest] == "\t" { rest += 1 }
            if display, indent.allSatisfy({ $0 == " " || $0 == "\t" }), rest == n || c[rest] == "\n" {
                let before = out[..<lineStart]
                if !before.isEmpty && !before.hasSuffix("\n\n") {
                    out = String(before) + "\n" + indent
                }
                out += ref
                if rest + 1 < n, c[rest + 1] != "\n" { out += "\n" }
                i = rest
            } else {
                out += ref
                i = end
            }
            found = true
            return true
        }

        while i < n {
            if atLineStart {
                let lineEnd = c[i...].firstIndex(of: "\n") ?? n
                let line = String(c[i..<lineEnd])
                let t = line.trimmingCharacters(in: .whitespaces)
                if let f = fence {
                    if t.hasPrefix(f) { fence = nil }
                    out += line
                    if lineEnd < n { out += "\n" }
                    i = lineEnd + 1
                    continue
                }
                if t.hasPrefix("```") || t.hasPrefix("~~~") {
                    fence = String(t.prefix(3))
                    out += line
                    if lineEnd < n { out += "\n" }
                    i = lineEnd + 1
                    continue
                }
                atLineStart = false
            }

            let ch = c[i]
            switch ch {
            case "\n":
                out.append(ch)
                i += 1
                atLineStart = true
                continue
            case "\\" where i + 1 < n:
                let next = c[i + 1]
                if next == "(", let close = indexOf("\\)", from: i + 2),
                   emit(String(c[i + 2..<close]), display: false, endingAt: close + 2) { continue }
                if next == "[", let close = indexOf("\\]", from: i + 2),
                   emit(String(c[i + 2..<close]), display: true, endingAt: close + 2) { continue }
                if next != "\n" {
                    out.append(ch); out.append(next)
                    i += 2
                    continue
                }
            case "`":
                // Copy a code span verbatim.
                var run = 0
                while i + run < n, c[i + run] == "`" { run += 1 }
                let ticks = String(repeating: "`", count: run)
                if let close = indexOf(ticks, from: i + run, escapes: false) {
                    out += String(c[i..<close + run])
                    i = close + run
                } else {
                    out += ticks
                    i += run
                }
                continue
            case "$":
                if i + 1 < n, c[i + 1] == "$" {
                    if let close = indexOf("$$", from: i + 2),
                       emit(String(c[i + 2..<close]), display: true, endingAt: close + 2) { continue }
                    out += "$$"
                    i += 2
                    continue
                }
                // Pandoc's rule, so prices stay prices: no space after the opener, none before
                // the closer, no digit after it, and both on one line.
                if i + 1 < n, !c[i + 1].isWhitespace, let close = inlineCloser(c, from: i + 1),
                   emit(String(c[i + 1..<close]), display: false, endingAt: close + 1) { continue }
            default:
                break
            }
            out.append(ch)
            i += 1
        }
        return found ? out : nil
    }

    private static func inlineCloser(_ c: [Swift.Character], from start: Int) -> Int? {
        var j = start
        while j < c.count {
            switch c[j] {
            case "\n": return nil
            case "\\": j += 2; continue
            case "$":
                if j > start, !c[j - 1].isWhitespace, !(j + 1 < c.count && c[j + 1].isNumber) { return j }
                return nil
            default: j += 1
            }
        }
        return nil
    }
}

// MARK: - Image references

enum MathURL {
    static let scheme = "mistmath"

    static func make(_ latex: String, display: Bool) -> String {
        let b64 = Data(latex.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "\(scheme)://\(display ? "d" : "t")/\(b64)"
    }

    static func parse(_ url: URL?) -> (latex: String, display: Bool)? {
        guard let url, url.scheme == scheme else { return nil }
        var b64 = String(url.path.drop { $0 == "/" })
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), let latex = String(data: data, encoding: .utf8) else { return nil }
        return (latex, url.host == "d")
    }
}

// MARK: - Rendering

@MainActor
enum MathRenderer {
    struct Rendered {
        let image: UIImage
        /// Distance from the image's bottom edge up to the formula's baseline.
        let baseline: CGFloat
    }

    private final class Box {
        let value: Rendered?
        init(_ value: Rendered?) { self.value = value }
    }

    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 400
        return c
    }()

    /// Typesets `latex` at the chat text size; nil if SwiftMath can't parse it.
    static func render(_ latex: String, display: Bool) -> Rendered? {
        let size = Theme.chatFontSize
        let key = "\(display)|\(size)|\(latex)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let result = typeset(latex, display: display, size: size)
        cache.setObject(Box(result), forKey: key)
        return result
    }

    private static func typeset(_ latex: String, display: Bool, size: CGFloat) -> Rendered? {
        let label = MTMathUILabel()
        label.displayErrorInline = false
        label.labelMode = display ? .display : .text
        label.fontSize = size
        label.textColor = .white
        label.latex = latex
        guard label.error == nil, label.mathList != nil else { return nil }
        let fit = label.intrinsicContentSize
        guard fit.width > 0, fit.height > 0 else { return nil }
        label.frame = CGRect(origin: .zero, size: fit)
        label.layoutSubviews()
        guard let list = label.displayList else { return nil }

        // Same vertical placement as MTMathUILabel, so the baseline sits `descent` above the bottom.
        let height = max(list.ascent + list.descent, size / 2)
        let baseline = (fit.height - height) / 2 + list.descent
        let image = UIGraphicsImageRenderer(size: fit, format: .preferred()).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: fit.height)
            cg.scaleBy(x: 1, y: -1)
            list.draw(cg)
        }
        return Rendered(image: image.withBaselineOffset(fromBottom: baseline), baseline: baseline)
    }
}

// MARK: - MarkdownUI providers

/// Formulas inside a line of text.
struct MathInlineImageProvider: InlineImageProvider {
    func image(with url: URL, label: String) async throws -> Image {
        guard let (latex, display) = MathURL.parse(url) else {
            return try await DefaultInlineImageProvider.default.image(with: url, label: label)
        }
        // Throwing here would drop every image in the paragraph, so a miss shows the source.
        let image = await MainActor.run { MathRenderer.render(latex, display: display)?.image }
        return image.map { Image(uiImage: $0) } ?? Image(systemName: "function")
    }
}

/// A paragraph that's only a formula, usually display math.
struct MathImageProvider: ImageProvider {
    func makeImage(url: URL?) -> some View {
        if let (latex, display) = MathURL.parse(url) {
            MathBlock(latex: latex, display: display)
        } else {
            DefaultImageProvider.default.makeImage(url: url)
        }
    }
}

private struct MathBlock: View {
    let latex: String
    let display: Bool

    var body: some View {
        if let r = MathRenderer.render(latex, display: display) {
            let image = Image(uiImage: r.image)
            ViewThatFits(in: .horizontal) {
                image
                ScrollView(.horizontal, showsIndicators: false) { image }
            }
            .padding(.vertical, display ? 4 : 0)
            .accessibilityLabel(latex)
        } else {
            Text(latex).font(.system(size: Theme.chatFontSize, design: .monospaced))
        }
    }
}
