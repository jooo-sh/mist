import Charts
import MapKit
import SwiftUI

// Native components the agent writes as ```mist-ui fenced JSON. The spec lives in the
// `mist-app` OpenClaw skill; keep the two in sync.

extension EnvironmentValues {
    /// Sends a chat message as the user (poll votes, buttons).
    @Entry var sendMessage: (String) -> Void = { _ in }
    /// Stable prefix for a component's on-device state, such as poll votes.
    @Entry var genUIKey: String = ""
    /// A tile-style component (ticker, metric, link) shown on its own draws as a full card.
    @Entry var genStandalone = false
}

// MARK: - Splitting a reply into bubbles and components

enum ReplySegment: Identifiable, Equatable {
    case text(id: String, String)
    case voice(id: String, VoiceNotePayload)
    case buildingVoice(id: String)
    case component(id: String, JSONValue)
    case building(id: String)
    case invalid(id: String, String)

    var id: String {
        switch self {
        case .text(let id, _), .voice(let id, _), .buildingVoice(let id),
             .component(let id, _), .building(let id), .invalid(let id, _): id
        }
    }
}

enum ReplySegmenter {
    static let fenceNames: Set<String> = ["mist-ui", "mistui", "mist"]

    /// Splits on `[[tts:text]]...[[/tts:text]]` voice blocks, component fences, then blank lines
    /// (each paragraph is its own bubble, the way agents write for chat apps). Lists, tables and
    /// code stay with their bubble. When `completedOnly` is true, holds back the trailing
    /// in-progress bubble, voice note, or component so live replies only emit finished segments.
    static func split(_ text: String, baseID: String, completedOnly: Bool = false) -> [ReplySegment] {
        if !text.localizedCaseInsensitiveContains("[[tts") {
            return splitFencesAndBubbles(text, baseID: baseID, startIndex: 0, completedOnly: completedOnly)
        }
        return splitWithVoice(text, baseID: baseID, completedOnly: completedOnly)
    }

    private static func splitWithVoice(_ text: String, baseID: String, completedOnly: Bool) -> [ReplySegment] {
        var out: [ReplySegment] = []
        func nextID() -> String { out.isEmpty ? baseID : "\(baseID)#\(out.count)" }

        // Scan for `[[tts:text]]...[[/tts:text]]` blocks and standalone `[[tts]]` / `[[tts:k=v]]` tags.
        var cursor = text.startIndex
        var hasExplicitVoiceBlock = false
        var hasStandaloneTtsTag = false
        var plainParts: [(range: Range<String.Index>, isTrailing: Bool)] = []

        func findTag(from start: String.Index) -> (kind: String, range: Range<String.Index>)? {
            var i = start
            while let open = text[i...].range(of: "[[") {
                guard let close = text[open.upperBound...].range(of: "]]") else { return nil }
                let raw = text[open.upperBound..<close.lowerBound]
                    .filter { !$0.isWhitespace }
                    .lowercased()
                let fullRange = open.lowerBound..<close.upperBound
                if raw == "tts:text" { return ("open", fullRange) }
                if raw == "/tts:text" { return ("close", fullRange) }
                if raw == "tts" || raw == "/tts" || (raw.hasPrefix("tts:") && raw.contains("=")) {
                    return ("flag", fullRange)
                }
                i = close.upperBound
            }
            return nil
        }

        while cursor < text.endIndex {
            guard let tag = findTag(from: cursor) else {
                let tail = String(text[cursor...])
                if !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    plainParts.append((cursor..<text.endIndex, true))
                    out.append(contentsOf: splitFencesAndBubbles(tail, baseID: baseID, startIndex: out.count, completedOnly: completedOnly))
                }
                cursor = text.endIndex
                break
            }

            let before = String(text[cursor..<tag.range.lowerBound])
            if !before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                plainParts.append((cursor..<tag.range.lowerBound, false))
                out.append(contentsOf: splitFencesAndBubbles(before, baseID: baseID, startIndex: out.count, completedOnly: false))
            }

            switch tag.kind {
            case "open":
                hasExplicitVoiceBlock = true
                // Find matching closing `[[/tts:text]]`
                var scan = tag.range.upperBound
                var closeRange: Range<String.Index>?
                while let next = findTag(from: scan) {
                    if next.kind == "close" {
                        closeRange = next.range
                        break
                    }
                    scan = next.range.upperBound
                }
                if let closeRange {
                    let spoken = String(text[tag.range.upperBound..<closeRange.lowerBound])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !spoken.isEmpty {
                        out.append(.voice(id: nextID(), VoiceNotePayload(text: spoken)))
                    }
                    cursor = closeRange.upperBound
                } else {
                    // Unclosed `[[tts:text]]`
                    if completedOnly {
                        // Hold back while still streaming so raw TTS text never flashes as a bubble.
                    } else {
                        let spoken = String(text[tag.range.upperBound...])
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !spoken.isEmpty {
                            out.append(.voice(id: nextID(), VoiceNotePayload(text: spoken)))
                        } else {
                            out.append(.buildingVoice(id: nextID()))
                        }
                    }
                    cursor = text.endIndex
                }
            case "flag":
                hasStandaloneTtsTag = true
                cursor = tag.range.upperBound
            default:
                // Stray `[[/tts:text]]` without open
                cursor = tag.range.upperBound
            }
        }

        // If the reply used `[[tts]]` (or `[[tts:k=v]]`) without a `[[tts:text]]` block,
        // turn the spoken text into a voice note once finalized.
        if hasStandaloneTtsTag && !hasExplicitVoiceBlock && !completedOnly {
            let spoken = out.compactMap { seg -> String? in
                if case .text(_, let t) = seg { return t }
                return nil
            }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !spoken.isEmpty {
                out.removeAll { if case .text = $0 { return true }; return false }
                out.insert(.voice(id: baseID, VoiceNotePayload(text: spoken)), at: 0)
            }
        }
        return out
    }

    private static func splitFencesAndBubbles(_ text: String, baseID: String, startIndex: Int, completedOnly: Bool) -> [ReplySegment] {
        var out: [ReplySegment] = []
        var buffer: [String] = []
        var component: [String]?
        var inCode = false

        func nextID() -> String {
            let idx = startIndex + out.count
            return idx == 0 ? baseID : "\(baseID)#\(idx)"
        }
        func flush(all: Bool) {
            for chunk in bubbles(buffer, completedOnly: !all) { out.append(.text(id: nextID(), chunk)) }
            buffer = []
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if component != nil {
                if trimmed.hasPrefix("```") {
                    let raw = component!.joined(separator: "\n")
                    if let json = JSONValue.parse(Data(raw.utf8)) {
                        out.append(.component(id: nextID(), json))
                    } else {
                        out.append(.invalid(id: nextID(), raw))
                    }
                    component = nil
                } else {
                    component!.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                let lang = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                if !inCode && fenceNames.contains(lang) {
                    flush(all: true)
                    component = []
                    continue
                }
                inCode.toggle()
            }
            buffer.append(line)
        }
        if component != nil {
            if !completedOnly {
                flush(all: true)
                out.append(.building(id: nextID()))
            }
        } else {
            flush(all: !completedOnly)
        }
        return out
    }

    /// Returns only the completed bubbles/components from an in-flight reply.
    static func completedLive(_ rawText: String) -> [ReplySegment] {
        // Hide a tag that's still being typed, e.g. a trailing `[[rea`.
        let cleaned = MessageText.cleanAssistant(MessageText.dropUnclosedTag(rawText)).0
        guard !cleaned.isEmpty else { return [] }
        return split(cleaned, baseID: "live", completedOnly: true)
    }

    private static func bubbles(_ lines: [String], completedOnly: Bool = false) -> [String] {
        var chunks: [[String]] = [[]]
        var inCode = false
        var inMath = false
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { inCode.toggle() }
            // Keep a `$$ … $$` or `\[ … \]` block whole even if it has blank lines.
            if !inCode {
                if line.components(separatedBy: "$$").count % 2 == 0 { inMath.toggle() }
                if !inMath, t.hasPrefix("\\["), !t.contains("\\]") { inMath = true }
                else if inMath, t.contains("\\]") { inMath = false }
            }
            if !inCode && !inMath && t.isEmpty {
                if !(chunks.last?.isEmpty ?? true) { chunks.append([]) }
                continue
            }
            // Keep list items and table rows attached to the chunk before them.
            if chunks.last!.isEmpty, chunks.count > 1, isContinuation(t) {
                chunks.removeLast()
                chunks[chunks.count - 1].append("")
            }
            chunks[chunks.count - 1].append(line)
        }
        if completedOnly {
            guard chunks.count > 1 else { return [] }
            let last = chunks.last!
            if last.isEmpty || (last.count == 1 && couldBeContinuation(last[0].trimmingCharacters(in: .whitespaces))) {
                chunks.removeLast(2)
            } else {
                chunks.removeLast()
            }
        }
        return chunks.map { $0.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func isContinuation(_ line: String) -> Bool {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("|") { return true }
        // `^\d+[.)]\s`, without a Regex (this runs per line on every streamed token).
        guard let p = numberedPrefix(line), p.hasMarker else { return false }
        return p.rest.first?.isWhitespace == true
    }

    /// True if a single partial line could still become a list continuation on the next token.
    private static func couldBeContinuation(_ line: String) -> Bool {
        if line == "-" || line == "*" { return true }
        // `^\d+[.)]?$`
        guard let p = numberedPrefix(line) else { return false }
        return p.rest.isEmpty
    }

    /// Splits leading ASCII digits and an optional `.`/`)`; nil when the line doesn't start with a digit.
    private static func numberedPrefix(_ line: String) -> (hasMarker: Bool, rest: Substring)? {
        let rest = line.drop { $0.isASCII && $0.isNumber }
        guard rest.startIndex != line.startIndex else { return nil }
        if let c = rest.first, c == "." || c == ")" { return (true, rest.dropFirst()) }
        return (false, rest)
    }
}

// MARK: - Root

struct GenUIView: View {
    let node: JSONValue
    /// Types that draw their own card, so they aren't wrapped in another.
    static let selfChromed: Set<String> = ["card", "song", "track", "album", "media", "video", "podcast", "embed",
                                           "ticker", "metric", "stat", "link", "voice", "audio"]

    var body: some View {
        let roots = node.array ?? [node]
        VStack(alignment: .leading, spacing: 8) {
            ForEach(roots.indices, id: \.self) { i in
                let n = roots[i]
                if Self.selfChromed.contains(n.type) {
                    GenNode(node: n, path: "\(i)", depth: 0)
                        .environment(\.genStandalone, true)
                } else {
                    GenNode(node: n, path: "\(i)", depth: 1)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .genCardChrome()
                }
            }
        }
    }
}

struct BuildingComponent: View {
    @State private var pulse = false
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Building…").font(.subheadline).foregroundStyle(Theme.secondaryText)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .genCardChrome()
        .opacity(pulse ? 0.6 : 1)
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { pulse = true } }
    }
}

extension View {
    func genCardChrome() -> some View {
        background(Theme.bubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.hairline))
    }

    func genTile() -> some View { modifier(GenTile()) }
}

struct GenTile: ViewModifier {
    @Environment(\.genStandalone) private var standalone
    func body(content: Content) -> some View {
        if standalone {
            content.padding(14).frame(maxWidth: .infinity, alignment: .leading).genCardChrome()
        } else {
            content.padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

// MARK: - Node

struct GenNode: View {
    let node: JSONValue
    let path: String
    var depth = 1

    var body: some View {
        switch node.type {
        case "card": GenCard(node: node, path: path, depth: depth)
        case "vstack", "stack", "column":
            VStack(alignment: node.horizontalAlignment, spacing: node.num("spacing").map { CGFloat($0) } ?? 8) { children }
                .frame(maxWidth: .infinity, alignment: Alignment(horizontal: node.horizontalAlignment, vertical: .center))
        case "hstack", "row":
            HStack(alignment: .center, spacing: node.num("spacing").map { CGFloat($0) } ?? 8) { children }
        case "grid":
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top),
                                     count: max(1, min(4, node.num("columns").map(Int.init) ?? 2))),
                      alignment: .leading, spacing: 8) { children }
        case "text": GenText(node: node)
        case "metric", "stat": GenMetric(node: node)
        case "ticker": GenTicker(node: node)
        case "chart": GenChart(node: node)
        case "progress": GenProgress(node: node)
        case "gauge": GenGauge(node: node)
        case "list": GenList(node: node)
        case "table": GenTable(node: node)
        case "poll": GenPoll(node: node, path: path)
        case "buttons", "button": GenButtons(node: node)
        case "checklist": GenChecklist(node: node, path: path)
        case "countdown", "timer": GenCountdown(node: node)
        case "image": GenImage(node: node)
        case "map": GenMap(node: node)
        case "link": GenLink(node: node)
        case "song", "track", "album", "media", "video", "podcast": GenMedia(node: node)
        case "voice", "audio":
            if let payload = VoiceNotePayload(node: node) {
                VoiceNoteBubble(payload: payload)
            }
        case "embed":
            if let url = node.str("url").flatMap(URL.init(string:)) {
                if MediaService.detect(url) != nil { GenMedia(node: node) } else { RichLinkCard(url: url) }
            }
        case "badge", "tag": GenBadge(text: node.str("text") ?? node.str("label") ?? "", color: node.color("color"))
        case "callout", "note": GenCallout(node: node)
        case "divider": Divider().overlay(Theme.hairline)
        case "spacer": Spacer(minLength: CGFloat(node.num("size") ?? 8))
        default:
            if !node.nodes("children").isEmpty {
                VStack(alignment: .leading, spacing: 8) { children }
            } else if let t = node.str("text") ?? node.str("title") {
                GenText(node: ["text": .string(t)])
            } else {
                Text(node.compactDescription).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private var children: some View {
        let kids = node.nodes("children")
        return ForEach(kids.indices, id: \.self) { i in
            GenNode(node: kids[i], path: "\(path).\(i)", depth: depth + 1)
        }
    }
}

// MARK: - Components

struct GenCard: View {
    let node: JSONValue
    let path: String
    let depth: Int

    var body: some View {
        let kids = node.nodes("children")
        VStack(alignment: .leading, spacing: 12) {
            if node.str("title") != nil || node.str("icon") != nil {
                HStack(spacing: 10) {
                    if let icon = node.str("icon") {
                        GenIcon(name: icon, color: node.color("color"), size: 30)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        if let t = node.str("title") { Text(t).font(.headline) }
                        if let s = node.str("subtitle") { Text(s).font(.caption).foregroundStyle(Theme.secondaryText) }
                    }
                    Spacer(minLength: 0)
                    if let b = node.str("badge") { GenBadge(text: b, color: node.color("color")) }
                }
            }
            ForEach(kids.indices, id: \.self) { i in
                GenNode(node: kids[i], path: "\(path).\(i)", depth: depth + 1)
            }
            .environment(\.genStandalone, false)
        }
        .padding(depth == 0 ? 14 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if depth == 0 {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.bubble)
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.hairline))
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05))
            }
        }
    }
}

struct GenText: View {
    let node: JSONValue
    var body: some View {
        let raw = node.str("text") ?? ""
        let attr = (try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(raw)
        Text(attr)
            .font(font)
            .foregroundStyle(node.str("color") == nil ? (isSecondary ? Theme.secondaryText : Theme.text) : node.color("color"))
            .multilineTextAlignment(node.str("align") == "center" ? .center : node.str("align") == "trailing" ? .trailing : .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var isSecondary: Bool { ["caption", "footnote", "secondary"].contains(node.str("style") ?? "") }

    private var font: Font {
        switch node.str("style") {
        case "largeTitle", "hero": .system(size: 34, weight: .bold, design: .rounded)
        case "title": .title2.bold()
        case "headline": .headline
        case "subheadline": .subheadline
        case "caption", "secondary": .caption
        case "footnote": .footnote
        case "mono", "code": .system(size: 14, design: .monospaced)
        default: .body
        }
    }
}

struct GenIcon: View {
    let name: String
    let color: Color
    var size: CGFloat = 28
    var body: some View {
        Group {
            if name.unicodeScalars.first?.properties.isEmojiPresentation == true || name.count <= 2 {
                Text(name).font(.system(size: size * 0.55))
            } else {
                Image(systemName: name).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(color)
            }
        }
        .frame(width: size, height: size)
        .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
    }
}

struct GenBadge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
    }
}

struct GenDelta: View {
    let value: JSONValue?
    var percent: JSONValue?
    var body: some View {
        let n = value?.double ?? percent?.double ?? Double((value?.string ?? "").replacingOccurrences(of: "%", with: "")) ?? 0
        let color: Color = n > 0 ? .green : n < 0 ? Color(hex: 0xFF6B8A) : Theme.secondaryText
        HStack(spacing: 3) {
            Image(systemName: n > 0 ? "arrow.up.right" : n < 0 ? "arrow.down.right" : "minus")
                .font(.system(size: 10, weight: .bold))
            Text([value.map { GenFormat.signed($0) }, percent.map { "(" + GenFormat.signed($0, suffix: "%") + ")" }]
                .compactMap { $0 }.joined(separator: " "))
        }
        .font(.system(size: 12, weight: .semibold).monospacedDigit())
        .foregroundStyle(color)
    }
}

struct GenMetric: View {
    let node: JSONValue
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let icon = node.str("icon") { Image(systemName: icon).font(.caption).foregroundStyle(node.color("color")) }
                Text(node.str("label") ?? node.str("title") ?? "").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Text(GenFormat.value(node["value"], prefix: node.str("prefix"), suffix: node.str("suffix") ?? node.str("unit")))
                .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(node.str("color") == nil ? Theme.text : node.color("color"))
                .lineLimit(1).minimumScaleFactor(0.6)
            if node["delta"] != nil || node["deltaPercent"] != nil {
                GenDelta(value: node["delta"], percent: node["deltaPercent"])
            }
            if let c = node.str("caption") { Text(c).font(.caption2).foregroundStyle(Theme.secondaryText) }
        }
        .genTile()
    }
}

struct GenTicker: View {
    let node: JSONValue
    var body: some View {
        let spark = (node["spark"]?.array ?? node["history"]?.array ?? []).compactMap(\.double)
        let change = node["change"]?.double ?? node["changePercent"]?.double ?? 0
        let color: Color = change >= 0 ? .green : Color(hex: 0xFF6B8A)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(node.str("symbol") ?? "—").font(.system(size: 16, weight: .bold))
                if let name = node.str("name") {
                    Text(name).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if spark.count > 1 {
                Chart(Array(spark.enumerated()), id: \.offset) { p in
                    AreaMark(x: .value("t", p.offset), yStart: .value("min", spark.min()!), yEnd: .value("v", p.element))
                        .foregroundStyle(LinearGradient(colors: [color.opacity(0.3), .clear], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("t", p.offset), y: .value("v", p.element))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1.6))
                        .interpolationMethod(.catmullRom)
                }
                .chartXAxis(.hidden).chartYAxis(.hidden)
                .chartYScale(domain: spark.min()! ... max(spark.max()!, spark.min()! + 0.0001))
                .frame(width: 72, height: 30)
            }
            VStack(alignment: .trailing, spacing: 3) {
                Text(GenFormat.price(node["price"] ?? node["value"], currency: node.str("currency")))
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                GenDelta(value: node["change"], percent: node["changePercent"])
            }
        }
        .genTile()
    }
}

struct GenChart: View {
    let node: JSONValue

    struct Point: Identifiable {
        let id: Int
        let series: String
        let label: String
        let number: Double?
        let date: Date?
        let y: Double
    }

    var body: some View {
        let (points, names, colors) = parse()
        let kind = node.str("kind") ?? node.str("style") ?? "line"
        VStack(alignment: .leading, spacing: 8) {
            if let t = node.str("title") { Text(t).font(.subheadline.weight(.semibold)) }
            if points.isEmpty {
                Text("No data").font(.caption).foregroundStyle(Theme.secondaryText)
            } else if kind == "pie" || kind == "donut" {
                Chart(points) { p in
                    SectorMark(angle: .value("Value", p.y), innerRadius: .ratio(kind == "pie" ? 0 : 0.58), angularInset: 1.5)
                        .cornerRadius(4)
                        .foregroundStyle(by: .value("Label", p.label))
                }
                .chartForegroundStyleScale(range: GenColor.palette)
                .frame(height: CGFloat(node.num("height") ?? 200))
            } else {
                chart(points, kind: kind)
                    .chartForegroundStyleScale(domain: names, range: colors)
                    .chartLegend(names.count > 1 ? .visible : .hidden)
                    .chartXAxis { AxisMarks { AxisGridLine().foregroundStyle(Theme.hairline); AxisValueLabel().foregroundStyle(Theme.secondaryText) } }
                    .chartYAxis { AxisMarks { AxisGridLine().foregroundStyle(Theme.hairline); AxisValueLabel().foregroundStyle(Theme.secondaryText) } }
                    .frame(height: CGFloat(node.num("height") ?? 180))
            }
            if let c = node.str("caption") { Text(c).font(.caption).foregroundStyle(Theme.secondaryText) }
        }
    }

    @ViewBuilder
    private func chart(_ points: [Point], kind: String) -> some View {
        if points.allSatisfy({ $0.number != nil }) {
            Chart(points) { p in mark(p, x: p.number!, kind: kind) }
        } else if points.allSatisfy({ $0.date != nil }) {
            Chart(points) { p in mark(p, x: p.date!, kind: kind) }
        } else {
            Chart(points) { p in mark(p, x: p.label, kind: kind) }
        }
    }

    @ChartContentBuilder
    private func mark<X: Plottable>(_ p: Point, x: X, kind: String) -> some ChartContent {
        switch kind {
        case "bar":
            BarMark(x: .value("X", x), y: .value("Y", p.y))
                .foregroundStyle(by: .value("Series", p.series))
                .cornerRadius(4)
        case "point", "scatter":
            PointMark(x: .value("X", x), y: .value("Y", p.y))
                .foregroundStyle(by: .value("Series", p.series))
        case "area":
            AreaMark(x: .value("X", x), y: .value("Y", p.y))
                .foregroundStyle(by: .value("Series", p.series))
                .interpolationMethod(.catmullRom)
                .opacity(0.6)
        default:
            LineMark(x: .value("X", x), y: .value("Y", p.y))
                .foregroundStyle(by: .value("Series", p.series))
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
        }
    }

    private func parse() -> ([Point], [String], [Color]) {
        var series = node["series"]?.array ?? []
        if series.isEmpty, let data = node["data"] { series = [["name": .string(node.str("label") ?? "Value"), "data": data]] }
        var points: [Point] = []
        var names: [String] = []
        var colors: [Color] = []
        for (si, s) in series.enumerated() {
            let name = s.str("name") ?? "Series \(si + 1)"
            names.append(name)
            colors.append(s.str("color").map { GenColor.parse($0) } ?? GenColor.palette[si % GenColor.palette.count])
            let raw = s["data"]?.array ?? s["points"]?.array ?? []
            for (i, d) in raw.enumerated() {
                let xv: JSONValue? = d["x"] ?? d["label"] ?? d["date"]
                let y = d["y"]?.double ?? d["value"]?.double ?? d.double
                guard let y else { continue }
                let label = xv?.string ?? xv?.double.map { GenFormat.number($0) } ?? "\(i + 1)"
                points.append(Point(id: points.count, series: name, label: label,
                                    number: xv == nil ? Double(i) : xv?.double,
                                    date: xv?.string.flatMap(GenFormat.date), y: y))
            }
        }
        return (points, names, colors)
    }
}

struct GenProgress: View {
    let node: JSONValue
    var body: some View {
        let total = node.num("total") ?? node.num("max") ?? 1
        let value = node.num("value") ?? 0
        let fraction = total > 0 ? min(max(value / total, 0), 1) : 0
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(node.str("label") ?? "").font(.subheadline)
                Spacer()
                Text(node.str("valueLabel") ?? "\(Int((fraction * 100).rounded()))%")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.secondaryText)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule().fill(node.color("color")).frame(width: max(8, geo.size.width * fraction))
                }
            }
            .frame(height: 8)
            if let c = node.str("caption") { Text(c).font(.caption).foregroundStyle(Theme.secondaryText) }
        }
    }
}

struct GenGauge: View {
    let node: JSONValue
    var body: some View {
        let lo = node.num("min") ?? 0, hi = node.num("max") ?? 100
        let v = min(max(node.num("value") ?? 0, lo), hi)
        VStack(spacing: 6) {
            Gauge(value: v, in: lo...max(hi, lo + 1)) {
                EmptyView()
            } currentValueLabel: {
                Text(GenFormat.value(node["value"], suffix: node.str("unit"))).font(.system(.body, design: .rounded).bold())
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(node.color("color"))
            .scaleEffect(1.3)
            .frame(width: 84, height: 84)
            if let l = node.str("label") { Text(l).font(.caption).foregroundStyle(Theme.secondaryText) }
        }
        .frame(maxWidth: .infinity)
    }
}

struct GenList: View {
    let node: JSONValue
    var body: some View {
        let items = node["items"]?.array ?? []
        VStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                let it = items[i]
                if i > 0 { Divider().overlay(Theme.hairline).padding(.leading, it.str("icon") == nil ? 0 : 42) }
                HStack(spacing: 12) {
                    if let icon = it.str("icon") { GenIcon(name: icon, color: it.color("color"), size: 30) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(it.str("title") ?? it.string ?? "").font(.subheadline.weight(.medium))
                        if let s = it.str("subtitle") { Text(s).font(.caption).foregroundStyle(Theme.secondaryText) }
                    }
                    Spacer(minLength: 4)
                    if let t = it.str("trailing") ?? it["value"].map({ GenFormat.value($0) }) {
                        Text(t).font(.subheadline.monospacedDigit())
                            .foregroundStyle(it.str("trailingColor") == nil ? Theme.secondaryText : it.color("trailingColor"))
                    }
                }
                .padding(.vertical, 8)
            }
        }
    }
}

struct GenTable: View {
    let node: JSONValue
    var body: some View {
        let cols = (node["columns"]?.array ?? []).map { $0.string ?? GenFormat.value($0) }
        let rows = (node["rows"]?.array ?? []).map { ($0.array ?? []).map { $0.string ?? GenFormat.value($0) } }
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                if !cols.isEmpty {
                    GridRow { ForEach(cols.indices, id: \.self) { Text(cols[$0]).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText) } }
                    Divider().overlay(Theme.hairline)
                }
                ForEach(rows.indices, id: \.self) { r in
                    GridRow { ForEach(rows[r].indices, id: \.self) { Text(rows[r][$0]).font(.subheadline.monospacedDigit()) } }
                }
            }
        }
    }
}

struct GenPoll: View {
    @Environment(\.sendMessage) private var send
    @Environment(\.genUIKey) private var key
    @Environment(\.characterColor) private var accent
    let node: JSONValue
    let path: String
    @State private var picked: Set<Int> = []
    @State private var submitted = false

    private var storeKey: String { "poll|\(key)|\(path)" }

    var body: some View {
        let question = node.str("question") ?? node.str("title") ?? "Poll"
        let options = (node["options"]?.array ?? []).map { $0.string ?? $0.str("label") ?? GenFormat.value($0) }
        let multiple = node["multiple"]?.bool ?? false
        let votes = (node["votes"]?.array ?? []).map { $0.double ?? 0 }
        let showResults = submitted || votes.count == options.count
        let counts: [Double] = options.indices.map { i in (votes.indices.contains(i) ? votes[i] : 0) + (submitted && picked.contains(i) ? 1 : 0) }
        let total = max(counts.reduce(0, +), 1)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "chart.bar.doc.horizontal").foregroundStyle(accent)
                Text(question).font(.headline)
            }
            ForEach(options.indices, id: \.self) { i in
                Button {
                    guard !submitted else { return }
                    UISelectionFeedbackGenerator().selectionChanged()
                    if multiple {
                        if picked.contains(i) { picked.remove(i) } else { picked.insert(i) }
                    } else {
                        picked = [i]
                        submit(question: question, options: options)
                    }
                } label: {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06))
                        if showResults {
                            GeometryReader { geo in
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(accent.opacity(picked.contains(i) ? 0.35 : 0.15))
                                    .frame(width: geo.size.width * counts[i] / total)
                            }
                        }
                        HStack {
                            Image(systemName: picked.contains(i) ? (multiple ? "checkmark.square.fill" : "checkmark.circle.fill") : (multiple ? "square" : "circle"))
                                .foregroundStyle(picked.contains(i) ? accent : Theme.secondaryText)
                            Text(options[i]).font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                            Spacer()
                            if showResults {
                                Text("\(Int((counts[i] / total * 100).rounded()))%")
                                    .font(.subheadline.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(submitted)
            }
            if multiple && !submitted {
                Button("Submit") { submit(question: question, options: options) }
                    .buttonStyle(.glassProminent)
                    .tint(accent)
                    .disabled(picked.isEmpty)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if submitted {
                Text("You voted").font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .animation(.snappy, value: submitted)
        .onAppear {
            if let saved = UserDefaults.standard.array(forKey: storeKey) as? [Int] {
                picked = Set(saved)
                submitted = true
            }
        }
    }

    private func submit(question: String, options: [String]) {
        guard !picked.isEmpty else { return }
        submitted = true
        UserDefaults.standard.set(Array(picked).sorted(), forKey: storeKey)
        let choice = picked.sorted().map { "“\(options[$0])”" }.joined(separator: ", ")
        send("Voted \(choice) on “\(question)”")
    }
}

struct GenButtons: View {
    @Environment(\.sendMessage) private var send
    @Environment(\.openURL) private var openURL
    @Environment(\.characterColor) private var accent
    let node: JSONValue

    var body: some View {
        let items = node["items"]?.array ?? [node]
        let layout = items.count <= 2 && items.allSatisfy { ($0.str("label") ?? "").count < 16 }
            ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
        layout {
            ForEach(items.indices, id: \.self) { i in
                let it = items[i]
                let primary = (it.str("style") ?? (i == 0 ? "primary" : "secondary")) == "primary"
                Button {
                    Haptics.impact()
                    if let u = it.str("url"), let url = URL(string: u) { openURL(url) }
                    else { send(it.str("send") ?? it.str("label") ?? "") }
                } label: {
                    HStack(spacing: 6) {
                        if let icon = it.str("icon") { Image(systemName: icon) }
                        Text(it.str("label") ?? "OK")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(primary ? Theme.accentText : Theme.text)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(primary ? (it.str("color") == nil ? accent : it.color("color")) : Color.white.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct GenChecklist: View {
    @Environment(\.genUIKey) private var key
    @Environment(\.characterColor) private var accent
    let node: JSONValue
    let path: String
    @State private var done: [Int: Bool] = [:]

    private var storeKey: String { "check|\(key)|\(path)" }

    var body: some View {
        let items = node["items"]?.array ?? []
        VStack(alignment: .leading, spacing: 10) {
            if let t = node.str("title") { Text(t).font(.headline) }
            ForEach(items.indices, id: \.self) { i in
                let it = items[i]
                let isDone = done[i] ?? it["done"]?.bool ?? false
                Button {
                    done[i] = !isDone
                    UserDefaults.standard.set(done.reduce(into: [String: Bool]()) { $0["\($1.key)"] = $1.value }, forKey: storeKey)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isDone ? accent : Theme.secondaryText)
                        Text(it.str("text") ?? it.string ?? "")
                            .strikethrough(isDone)
                            .foregroundStyle(isDone ? Theme.secondaryText : Theme.text)
                            .multilineTextAlignment(.leading)
                    }
                    .font(.subheadline)
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear {
            let saved = UserDefaults.standard.dictionary(forKey: storeKey) as? [String: Bool] ?? [:]
            done = Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in Int(k).map { ($0, v) } })
        }
    }
}

struct GenCountdown: View {
    let node: JSONValue
    var body: some View {
        let target = node.str("to").flatMap(GenFormat.date) ?? node.num("to").map { Date(timeIntervalSince1970: $0 > 1e12 ? $0 / 1000 : $0) }
        VStack(alignment: .leading, spacing: 4) {
            if let l = node.str("label") ?? node.str("title") { Text(l).font(.caption).foregroundStyle(Theme.secondaryText) }
            if let target {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let s = max(0, Int(target.timeIntervalSince(ctx.date)))
                    Text(s == 0 ? (node.str("doneText") ?? "Now") : Self.format(s))
                        .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(node.str("color") == nil ? Theme.text : node.color("color"))
                        .contentTransition(.numericText(countsDown: true))
                }
                Text(target.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Theme.secondaryText)
            } else {
                Text("Invalid date").font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func format(_ s: Int) -> String {
        let d = s / 86_400, h = s % 86_400 / 3600, m = s % 3600 / 60, sec = s % 60
        let clock = String(format: "%02d:%02d:%02d", h, m, sec)
        return d > 0 ? "\(d)d \(clock)" : clock
    }
}

struct GenImage: View {
    let node: JSONValue
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CachedImage(url: node.str("url").flatMap(URL.init(string:))) { failed in
                if failed { Image(systemName: "photo").foregroundStyle(Theme.secondaryText) } else { ProgressView() }
            }
            .frame(maxWidth: .infinity)
            .frame(height: CGFloat(node.num("height") ?? 180))
            .background(Color.white.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            if let c = node.str("caption") { Text(c).font(.caption).foregroundStyle(Theme.secondaryText) }
        }
    }
}

struct GenMap: View {
    @Environment(\.openURL) private var openURL
    let node: JSONValue
    var body: some View {
        let lat = node.num("lat") ?? node.num("latitude") ?? 0
        let lon = node.num("lon") ?? node.num("lng") ?? node.num("longitude") ?? 0
        let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        let meters = (node.num("spanKm") ?? 2) * 1000
        let title = node.str("title") ?? ""
        VStack(alignment: .leading, spacing: 6) {
            Map(initialPosition: .region(MKCoordinateRegion(center: coord, latitudinalMeters: meters, longitudinalMeters: meters))) {
                Marker(title, coordinate: coord).tint(node.color("color"))
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .allowsHitTesting(false)
            .frame(height: CGFloat(node.num("height") ?? 160))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .onTapGesture {
                let q = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                if let url = URL(string: "maps://?ll=\(lat),\(lon)&q=\(q)") { openURL(url) }
            }
            if !title.isEmpty || node.str("subtitle") != nil {
                VStack(alignment: .leading, spacing: 1) {
                    if !title.isEmpty { Text(title).font(.subheadline.weight(.semibold)) }
                    if let s = node.str("subtitle") { Text(s).font(.caption).foregroundStyle(Theme.secondaryText) }
                }
            }
        }
    }
}

struct GenLink: View {
    let node: JSONValue
    var body: some View {
        let url = node.str("url").flatMap(URL.init(string:))
        Link(destination: url ?? URL(string: "about:blank")!) {
            HStack(spacing: 12) {
                GenIcon(name: node.str("icon") ?? "link", color: node.color("color"), size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.str("title") ?? url?.host() ?? "Link").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                    Text(node.str("subtitle") ?? url?.host() ?? "").font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption.weight(.bold)).foregroundStyle(Theme.secondaryText)
            }
            .genTile()
        }
        .disabled(url == nil)
    }
}

struct GenCallout: View {
    let node: JSONValue
    var body: some View {
        let color = node.color("color")
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: node.str("icon") ?? "info.circle.fill").foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                if let t = node.str("title") { Text(t).font(.subheadline.weight(.semibold)) }
                if let t = node.str("text") { GenText(node: ["text": .string(t), "style": "subheadline"]) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Helpers

enum GenColor {
    static let palette: [Color] = Character.palette.map { Color(hex: $0) }

    static func parse(_ s: String) -> Color {
        let v = s.trimmingCharacters(in: .whitespaces).lowercased()
        if v.hasPrefix("#"), let n = UInt32(v.dropFirst(), radix: 16), v.count == 7 { return Color(hex: n) }
        switch v {
        case "green", "up", "positive", "success": return .green
        case "red", "down", "negative", "danger", "error": return Color(hex: 0xFF6B8A)
        case "orange", "warning": return .orange
        case "yellow": return .yellow
        case "blue": return Color(hex: 0x8AB4FF)
        case "purple", "violet": return Color(hex: 0xB69CFF)
        case "pink": return Color(hex: 0xFF8AD8)
        case "teal", "cyan": return Color(hex: 0x4FD8FF)
        case "mint": return Color(hex: 0x6EE7B7)
        case "gray", "grey", "secondary": return Theme.secondaryText
        case "white": return .white
        default: return Theme.accent
        }
    }
}

enum GenFormat {
    static func number(_ n: Double) -> String {
        n.formatted(.number.precision(.fractionLength(0...(abs(n) < 1 ? 4 : 2))))
    }

    static func value(_ v: JSONValue?, prefix: String? = nil, suffix: String? = nil) -> String {
        let n = v?.double
        let core = v?.string ?? n.map { number(abs($0)) } ?? "—"
        let sign = (n ?? 0) < 0 ? "-" : ""
        return sign + (prefix ?? "") + core + (suffix.map { $0.hasPrefix("%") ? $0 : " " + $0 } ?? "")
    }

    static func signed(_ v: JSONValue, suffix: String = "") -> String {
        if let s = v.string { return s }
        guard let n = v.double else { return "" }
        return (n > 0 ? "+" : "") + number(n) + suffix
    }

    static func price(_ v: JSONValue?, currency: String?) -> String {
        guard let n = v?.double else { return v?.string ?? "—" }
        let symbols = ["USD": "$", "EUR": "€", "GBP": "£", "JPY": "¥", "BTC": "₿"]
        let c = currency ?? "USD"
        let sym = symbols[c.uppercased()] ?? (c.count <= 2 ? c : "")
        let digits = abs(n) < 1 ? 4 : 2
        let body = abs(n).formatted(.number.precision(.fractionLength(digits)))
        return (n < 0 ? "-" : "") + sym + body + (sym.isEmpty ? " " + c : "")
    }

    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withFullDate]
        return f.date(from: s)
    }
}

extension JSONValue {
    var type: String { self["type"]?.string?.lowercased() ?? "" }
    func str(_ k: String) -> String? { self[k]?.string ?? self[k]?.double.map { GenFormat.number($0) } }
    func num(_ k: String) -> Double? { self[k]?.double ?? self[k]?.string.flatMap(Double.init) }
    func nodes(_ k: String) -> [JSONValue] { self[k]?.array ?? [] }
    func color(_ k: String) -> Color { self[k]?.string.map(GenColor.parse) ?? Theme.accent }

    var horizontalAlignment: HorizontalAlignment {
        switch self["align"]?.string {
        case "center": .center
        case "trailing", "right": .trailing
        default: .leading
        }
    }
}
