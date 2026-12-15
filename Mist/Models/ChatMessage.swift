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

enum MessagePart: Identifiable, Equatable {
    case text(id: String, String)
    case thinking(id: String, String)
    case tool(ToolCall)
    case image(id: String, caption: String)

    var id: String {
        switch self {
        case .text(let id, _), .thinking(let id, _), .image(let id, _): return id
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

    /// Text, images and components only: tool calls and thinking stay hidden.
    var isVisible: Bool {
        parts.contains { switch $0 { case .text, .image: true; default: false } }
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
            var parts: [MessagePart] = []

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
                    parts.append(.image(id: pid, caption: b["alt"]?.string ?? b["fileName"]?.string ?? "Image"))
                default: break
                }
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
                index(parts, msg: last, offset: base, into: &toolIndex)
            } else {
                out.append(ChatMessage(id: rowId, role: role, parts: parts, timestamp: ts))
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
                    out[i].parts[p] = .text(id: id, MessageText.stripVia(t))
                case .assistant:
                    let (text, reaction) = MessageText.cleanAssistant(t)
                    if let reaction, let u = lastUser { out[u].agentReaction = reaction }
                    out[i].parts[p] = .text(id: id, text)
                case .system: break
                }
            }
            out[i].parts.removeAll { if case .text(_, let t) = $0 { t.isEmpty } else { false } }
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

    static func text(of message: JSONValue?) -> String {
        guard let message else { return "" }
        if let s = message["content"]?.string { return s }
        if let s = message["text"]?.string { return s }
        return (message["content"]?.array ?? [])
            .compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }
            .joined()
    }
}

enum MessageText {
    /// Tag the app adds to everything it sends, so the agent knows it can use components.
    static let viaTag = "[via mist app]"
    static let silentReplies: Set<String> = ["NO_REPLY", "HEARTBEAT_OK", "NOOP"]

    /// Removes a leading `[via …]` delivery tag from user messages.
    static func stripVia(_ text: String) -> String {
        text.replacing(#/^\s*\[via [^\]]*\]\s*/#, with: "")
    }

    /// Returns visible text and the first `[[react:emoji]]`, dropping other `[[tag]]` directives.
    static func cleanAssistant(_ text: String) -> (String, String?) {
        let reaction = text.firstMatch(of: #/\[\[\s*react\s*:\s*([^\]]+?)\s*\]\]/#).map { String($0.1) }
        var t = text.replacing(#/\[\[\s*[a-z_]+(?:\s*:[^\]]*)?\]\]/#, with: "")
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if silentReplies.contains(t) { t = "" }
        return (t, reaction)
    }
}
