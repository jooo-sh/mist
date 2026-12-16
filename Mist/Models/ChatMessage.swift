import Foundation

struct ToolCall: Identifiable, Equatable {
    let id: String
    var name: String
    var title: String?
    var arguments: JSONValue?
    var result: String?
    var isError = false
    var isRunning = false

    /// Strips MCP prefixes: `mcp__openclaw__exec` -> `exec`.
    var displayName: String {
        if let title, !title.isEmpty { return title }
        return name.components(separatedBy: "__").last ?? name
    }
}

/// Where a chat image comes from: a gateway media ref or URL from history, or a copy kept on
/// this device for an image the user just sent (until history returns the server's copy).
struct ImageRef: Equatable {
    var caption: String
    /// `media://inbound/…`, a gateway path (`/api/chat/media/…`) or an absolute URL.
    var source: String?
    var localID: UUID?
    var width: Double?
    var height: Double?
    var sizeBytes: Int?

    var aspectRatio: CGFloat? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return CGFloat(width / height)
    }

    /// Image entries from `__openclaw.media` (attachments the gateway stored for a message).
    static func fromMedia(_ v: JSONValue?) -> [ImageRef] {
        (v?.array ?? []).compactMap { m in
            let type = m["contentType"]?.string ?? m["mimeType"]?.string ?? ""
            guard m["kind"]?.string == "image" || type.hasPrefix("image/"),
                  let url = m["url"]?.string ?? m["path"]?.string, !url.isEmpty else { return nil }
            return ImageRef(caption: m["fileName"]?.string ?? "Image", source: url,
                            width: m["width"]?.double, height: m["height"]?.double, sizeBytes: m["sizeBytes"]?.int)
        }
    }

    /// An `image` content block. Blocks without a URL borrow the next stored media entry.
    static func fromBlock(_ b: JSONValue, media: inout [ImageRef]) -> ImageRef {
        var ref = ImageRef(caption: b["alt"]?.string ?? b["fileName"]?.string ?? "Image",
                           source: b["url"]?.string ?? b["openUrl"]?.string,
                           width: b["width"]?.double, height: b["height"]?.double, sizeBytes: b["sizeBytes"]?.int)
        if ref.source == nil, !media.isEmpty {
            let m = media.removeFirst()
            ref.source = m.source
            ref.width = ref.width ?? m.width
            ref.height = ref.height ?? m.height
            ref.sizeBytes = ref.sizeBytes ?? m.sizeBytes
        }
        return ref
    }
}

enum MessagePart: Identifiable, Equatable {
    case text(id: String, String)
    case thinking(id: String, String)
    case tool(ToolCall)
    case image(id: String, ImageRef)
    case audio(id: String, url: String, fileName: String?, transcript: String?)

    var id: String {
        switch self {
        case .text(let id, _), .thinking(let id, _), .image(let id, _), .audio(let id, _, _, _): return id
        case .tool(let t): return "tool-\(t.id)"
        }
    }
}

struct ChatMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant, system }
    let id: String
    let role: Role
    var parts: [MessagePart]
    var timestamp: Date?
    /// Emoji the character reacted with (`[[react:…]]` in their reply), shown on this message.
    var agentReaction: String?
    /// OpenClaw run that produced this reply (`__openclaw.runId` in history, `local-<runId>` live),
    /// so a locally committed reply can be matched to its server copy exactly.
    var runId: String?

    /// Text, images, audio and components only: tool calls and thinking stay hidden.
    var isVisible: Bool {
        parts.contains { switch $0 { case .text, .image, .audio: true; default: false } }
    }

    var plainText: String {
        parts.compactMap { if case .text(_, let t) = $0 { return t } else { return nil } }.joined(separator: "\n")
    }
}

enum TranscriptParser {
    /// Converts `chat.history` rows into display messages, attaching tool results to their calls
    /// and merging consecutive assistant rows into one turn.
    static func parse(_ rows: [JSONValue]) -> [ChatMessage] {
        var out: [ChatMessage] = []
        var toolIndex: [String: (msg: Int, part: Int)] = [:]

        for (rowIndex, row) in rows.enumerated() {
            let rawRole = row["role"]?.string ?? "assistant"
            let rowId = row["__openclaw"]?["id"]?.string ?? "row-\(rowIndex)"
            let ts = row["timestamp"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }
            let runId = row["__openclaw"]?["runId"]?.string
            let spoken = spokenText(of: row)
            var parts: [MessagePart] = []
            var media = ImageRef.fromMedia(row["__openclaw"]?["media"])

            let blocks: [JSONValue]
            if let s = row["content"]?.string { blocks = [["type": "text", "text": .string(s)]] }
            else { blocks = row["content"]?.array ?? [] }

            for (i, b) in blocks.enumerated() {
                let pid = "\(rowId)-\(i)"
                switch b["type"]?.string {
                case "text":
                    if let t = b["text"]?.string, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        parts.append(.text(id: pid, t))
                    }
                case "thinking":
                    if let t = b["thinking"]?.string, !t.isEmpty { parts.append(.thinking(id: pid, t)) }
                case "toolcall", "tool_use", "toolCall":
                    let callId = b["id"]?.string ?? pid
                    let call = ToolCall(id: callId, name: b["name"]?.string ?? "tool",
                                        title: b["arguments"]?["title"]?.string,
                                        arguments: b["arguments"] ?? b["input"])
                    parts.append(.tool(call))
                case "tool_result", "toolResult":
                    let callId = b["tool_use_id"]?.string ?? b["toolCallId"]?.string ?? ""
                    let text = resultText(b["content"])
                    let isError = b["is_error"]?.bool ?? b["isError"]?.bool ?? false
                    if let loc = toolIndex[callId] {
                        attach(result: text, isError: isError, to: &out[loc.msg], at: loc.part)
                    } else if let p = parts.lastIndex(where: { if case .tool(let t) = $0 { return t.id == callId } else { return false } }),
                              case .tool(var t) = parts[p] {
                        t.result = text; t.isError = isError; parts[p] = .tool(t)
                    }
                case "image":
                    parts.append(.image(id: pid, .fromBlock(b, media: &media)))
                case "audio":
                    if let url = b["url"]?.string ?? b["openUrl"]?.string, !url.isEmpty {
                        parts.append(.audio(
                            id: pid,
                            url: url,
                            fileName: b["fileName"]?.string,
                            transcript: b["transcript"]?.string ?? b["caption"]?.string ?? spoken
                        ))
                    }
                default: break
                }
            }
            if spoken != nil { parts = voiceFirst(parts) }
            // Attachments the gateway stored beside the text (how sent photos come back), shown
            // above the message like a captioned photo.
            let hasImageBlock = parts.contains { if case .image = $0 { true } else { false } }
            if !media.isEmpty, !hasImageBlock {
                parts = media.enumerated().map { .image(id: "\(rowId)-media-\($0.offset)", $0.element) } + parts
            }

            if rawRole == "toolResult" || rawRole == "tool" {
                // Standalone tool result rows: attach and skip.
                let callId = row["toolCallId"]?.string ?? row["tool_use_id"]?.string ?? ""
                if let loc = toolIndex[callId] {
                    attach(result: resultText(row["content"]), isError: row["isError"]?.bool ?? false, to: &out[loc.msg], at: loc.part)
                }
                continue
            }
            guard !parts.isEmpty else { continue }
            let role: ChatMessage.Role = rawRole == "user" ? .user : (rawRole == "system" ? .system : .assistant)

            if role == .assistant, let last = out.indices.last, out[last].role == .assistant {
                let base = out[last].parts.count
                out[last].parts.append(contentsOf: parts)
                if out[last].runId == nil { out[last].runId = runId }
                index(parts, msg: last, offset: base, into: &toolIndex)
            } else {
                out.append(ChatMessage(id: rowId, role: role, parts: parts, timestamp: ts, runId: runId))
                index(parts, msg: out.count - 1, offset: 0, into: &toolIndex)
            }
        }
        return clean(out)
    }

    /// Strips delivery tags and agent control tokens, and turns `[[react:…]]` into a reaction on
    /// the user message it answers.
    static func clean(_ messages: [ChatMessage]) -> [ChatMessage] {
        var out = messages
        var lastUser: Int?
        for i in out.indices {
            for p in out[i].parts.indices {
                guard case .text(let id, let t) = out[i].parts[p] else { continue }
                switch out[i].role {
                case .user:
                    var text = MessageText.stripVia(t)
                    // The gateway's stand-in text for a photo sent without a caption.
                    if text.trimmingCharacters(in: .whitespacesAndNewlines) == "[Image attachment]",
                       out[i].parts.contains(where: { if case .image = $0 { true } else { false } }) { text = "" }
                    out[i].parts[p] = .text(id: id, text)
                case .assistant:
                    let (text, reaction) = MessageText.cleanAssistant(t)
                    if let reaction, let u = lastUser { out[u].agentReaction = reaction }
                    out[i].parts[p] = .text(id: id, text)
                case .system: break
                }
            }
            out[i].parts.removeAll { if case .text(_, let t) = $0 { t.isEmpty } else { false } }
            // OpenClaw attaches a literal "Audio reply" text block alongside outgoing TTS audio;
            // hide that placeholder when the native audio bubble is present in the same message.
            let hasAudio = out[i].parts.contains { if case .audio = $0 { true } else { false } }
            if hasAudio {
                out[i].parts.removeAll {
                    if case .text(_, let t) = $0 {
                        return t.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Audio reply") == .orderedSame
                    }
                    return false
                }
            }
            if out[i].role == .user { lastUser = i }
        }
        return out.filter { !$0.parts.isEmpty }
    }

    private static func index(_ parts: [MessagePart], msg: Int, offset: Int, into map: inout [String: (msg: Int, part: Int)]) {
        for (i, p) in parts.enumerated() { if case .tool(let t) = p { map[t.id] = (msg, offset + i) } }
    }

    private static func attach(result: String, isError: Bool, to message: inout ChatMessage, at part: Int) {
        guard message.parts.indices.contains(part), case .tool(var t) = message.parts[part] else { return }
        t.result = result; t.isError = isError
        message.parts[part] = .tool(t)
    }

    static func resultText(_ v: JSONValue?) -> String {
        guard let v else { return "" }
        if let s = v.string { return s }
        if let arr = v.array {
            return arr.compactMap { $0["text"]?.string ?? ($0["type"]?.string == "image" ? "[image]" : nil) }.joined(separator: "\n")
        }
        return v.compactDescription
    }

    /// Whether a `final` chat event is something the agent actually said, as opposed to a gateway
    /// system event (e.g. "Exec completed (…)" when a background command finishes) that never
    /// shows up as a chat bubble.
    static func isAgentReply(_ message: JSONValue?, text: String) -> Bool {
        if let role = message?["role"]?.string, role != "assistant" { return false }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let systemPrefixes = ["Exec completed (", "Exec failed (", "Exec denied (", "System:"]
        return !systemPrefixes.contains { t.hasPrefix($0) }
    }

    static func text(of message: JSONValue?) -> String {
        guard let message else { return "" }
        if let s = message["content"]?.string { return s }
        if let s = message["text"]?.string { return s }
        return (message["content"]?.array ?? [])
            .compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }
            .joined()
    }

    /// The `[[tts:text]]` OpenClaw spoke for this reply. History drops it from the visible content
    /// but keeps it under `openclawDelivery.tts.text`.
    static func spokenText(of message: JSONValue) -> String? {
        guard let t = message["openclawDelivery"]?["tts"]?["text"]?.string,
              !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return t
    }

    /// OpenClaw stores a TTS reply as its leftover text followed by the audio; agents speak first
    /// and follow up in text, so show the voice note first.
    private static func voiceFirst(_ parts: [MessagePart]) -> [MessagePart] {
        let isAudio: (MessagePart) -> Bool = { if case .audio = $0 { true } else { false } }
        return parts.filter(isAudio) + parts.filter { !isAudio($0) }
    }

    /// Extracts visible parts (`text`, `image`, `audio`) from a single `chat` event message payload.
    static func parts(of message: JSONValue?, baseID: String) -> [MessagePart] {
        guard let message else { return [] }
        let spoken = spokenText(of: message)
        if let s = message["content"]?.string ?? message["text"]?.string {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [.text(id: "\(baseID)-0", s)]
        }
        var out: [MessagePart] = []
        var media = ImageRef.fromMedia(message["__openclaw"]?["media"])
        for (i, b) in (message["content"]?.array ?? []).enumerated() {
            let pid = "\(baseID)-\(i)"
            switch b["type"]?.string {
            case "text":
                if let t = b["text"]?.string, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    out.append(.text(id: pid, t))
                }
            case "image":
                out.append(.image(id: pid, .fromBlock(b, media: &media)))
            case "audio":
                if let url = b["url"]?.string ?? b["openUrl"]?.string, !url.isEmpty {
                    out.append(.audio(
                        id: pid,
                        url: url,
                        fileName: b["fileName"]?.string,
                        transcript: b["transcript"]?.string ?? b["caption"]?.string ?? spoken
                    ))
                }
            default: break
            }
        }
        return spoken == nil ? out : voiceFirst(out)
    }
}

enum MessageText {
    /// Tag the app adds to everything it sends, so the agent knows it can use components.
    static let viaTag = "[via mist app]"
    /// Marks messages spoken in a voice call, so the agent answers in plain speech.
    static let callTag = "[voice call]"
    static let silentReplies: Set<String> = ["NO_REPLY", "HEARTBEAT_OK", "NOOP"]

    /// Removes a leading `[via …]` delivery tag and `[voice call]` tag from user messages.
    static func stripVia(_ text: String) -> String {
        // Hand-rolled `^\s*\[via [^\]]*\]\s*`: Swift Regex is slow enough to show up per message.
        var body = text.drop(while: \.isWhitespace)
        var stripped = false
        if body.hasPrefix("[via "), let close = body.firstIndex(of: "]") {
            body = body[body.index(after: close)...].drop(while: \.isWhitespace)
            stripped = true
        }
        if body.hasPrefix(callTag) {
            body = body.dropFirst(callTag.count).drop(while: \.isWhitespace)
            stripped = true
        }
        return stripped ? String(body) : text
    }

    /// Returns visible text and the first `[[react:emoji]]`, dropping other `[[tag]]` directives
    /// while preserving `[[tts:text]]...[[/tts:text]]` and `[[tts]]` markers for `ReplySegmenter`.
    static func cleanAssistant(_ text: String) -> (String, String?) {
        var t = text
        var reaction: String?
        // Runs on streamed replies, so this is a hand-written scan rather than Swift Regex
        // (about 50x slower here). Most replies have no directives at all.
        if text.contains("[[") { (t, reaction) = stripDirectives(text) }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if silentReplies.contains(t) { t = "" }
        return (t, reaction)
    }

    /// Plain one-line preview text for the drawer and session list (replaces voice blocks cleanly).
    static func previewText(_ text: String) -> String {
        let stripped = stripVia(text)
        let cleaned = cleanAssistant(ReplyQuote.split(stripped)?.body ?? stripped).0
        guard cleaned.localizedCaseInsensitiveContains("[[tts") else { return cleaned }
        let segments = ReplySegmenter.split(cleaned, baseID: "preview")
        var parts: [String] = []
        for seg in segments {
            switch seg {
            case .text(_, let t):
                let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { parts.append(s) }
            case .voice:
                parts.append("Voice message")
            default: break
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Removes every `[[name]]` / `[[name: value]]` directive (`\[\[\s*[a-z_]+(?:\s*:[^\]]*)?\]\]`)
    /// except `[[tts:text]]` / `[[/tts:text]]` / `[[tts]]` voice markers, and returns the value
    /// of the first `[[react: emoji]]`.
    private static func stripDirectives(_ text: String) -> (String, String?) {
        let u = text.utf8
        let open = UInt8(ascii: "["), close = UInt8(ascii: "]")

        /// The directive starting at `i` (which holds `[[`): its name, value, raw inner, and end, or nil.
        func directive(at i: String.Index) -> (name: Substring, value: Substring?, closing: Bool, end: String.Index)? {
            let innerStart = u.index(i, offsetBy: 2)
            // Directives can't contain `]`, so one ends at the first `]`, which must be doubled.
            guard let c = u[innerStart...].firstIndex(of: close) else { return nil }
            let after = u.index(after: c)
            guard after < u.endIndex, u[after] == close else { return nil }
            var inner = text[innerStart..<c].drop(while: \.isWhitespace)
            let closing = inner.first == "/"
            if closing { inner = inner.dropFirst().drop(while: \.isWhitespace) }
            let name = inner.prefix { $0 == "_" || ($0.isASCII && $0.isLowercase) }
            guard !name.isEmpty else { return nil }
            let rest = inner[name.endIndex...]
            let end = u.index(after: after)
            if rest.isEmpty { return (name, nil, closing, end) }
            let colon = rest.drop(while: \.isWhitespace)
            guard colon.first == ":" else { return nil }
            return (name, colon.dropFirst(), closing, end)
        }

        /// Whether a directive is a TTS voice marker that `ReplySegmenter` should consume.
        func isVoiceDirective(_ d: (name: Substring, value: Substring?, closing: Bool, end: String.Index)) -> Bool {
            guard d.name == "tts" else { return false }
            let v = d.value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if d.closing { return v == "text" || v == nil }
            return v == nil || v == "text" || (v?.contains("=") == true)
        }

        /// Next `[[` at or after `i`.
        func nextOpen(_ i: String.Index) -> String.Index? {
            var j = i
            while let k = u[j...].firstIndex(of: open) {
                let n = u.index(after: k)
                if n < u.endIndex, u[n] == open { return k }
                j = n
            }
            return nil
        }

        var reaction: String?
        var i = u.startIndex
        while reaction == nil, let o = nextOpen(i) {
            if let d = directive(at: o), !d.closing, d.name == "react",
               let v = d.value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                reaction = v
            }
            i = u.index(after: o)
        }

        var out = ""
        out.reserveCapacity(u.count)
        var copied = u.startIndex
        i = u.startIndex
        while let o = nextOpen(i) {
            if let d = directive(at: o) {
                if isVoiceDirective(d) {
                    i = d.end
                } else {
                    out += text[copied..<o]
                    copied = d.end
                    i = d.end
                }
            } else {
                i = u.index(after: o)
            }
        }
        out += text[copied...]
        return (out, reaction)
    }

    /// Cuts a `[[tag` that's still being typed at the end of a streamed reply
    /// (same as replacing `\[\[[^\]]*$` with nothing).
    static func dropUnclosedTag(_ text: String) -> String {
        let afterClose = text.lastIndex(of: "]").map { text.index(after: $0) } ?? text.startIndex
        guard let open = text[afterClose...].range(of: "[[") else { return text }
        return String(text[..<open.lowerBound])
    }
}
