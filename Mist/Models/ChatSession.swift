import Foundation
import ImageIO
import UIKit

struct SessionRow: Identifiable, Equatable {
    let key: String
    var title: String
    var preview: String?
    var updatedAt: Date?
    var isMain: Bool
    var isRunning: Bool
    /// e.g. "Sonnet 5.5"
    var modelName: String?
    var id: String { key }

    init?(_ v: JSONValue) {
        guard let key = v["key"]?.string else { return nil }
        self.key = key
        let label = v["label"]?.string ?? v["derivedTitle"]?.string ?? v["displayName"]?.string
        isMain = v["isMain"]?.bool ?? false
        title = isMain ? "Main chat" : (label?.isEmpty == false ? label! : Self.humanize(key))
        preview = v["lastMessagePreview"]?.string
        let ts = v["updatedAt"]?.double ?? v["lastAssistantMessage"]?["timestamp"]?.double ?? v["createdAt"]?.double
        updatedAt = ts.map { Date(timeIntervalSince1970: $0 / 1000) }
        isRunning = v["hasActiveRun"]?.bool ?? false
        modelName = v["modelDisplayName"]?.string ?? v["model"]?.string
    }

    /// `agent:main:openai-user:notes-2` -> `Notes 2`, `agent:main:dashboard:6edd…` -> `Dashboard`.
    static func humanize(_ key: String) -> String {
        var parts = key.split(separator: ":").map(String.init)
        if parts.first == "agent", parts.count > 2 { parts.removeFirst(2) }
        let isID = { (s: String) in s.count >= 8 && s.allSatisfy { $0.isHexDigit || $0 == "-" } }
        let words = parts.filter { !isID($0) && !["openai-user", "direct", "dm"].contains($0) }
        guard let last = words.last else { return "Session" }
        let text = last.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

struct PendingAttachment: Identifiable, Equatable {
    let id = UUID()
    let fileName: String
    let mimeType: String
    let data: Data
    /// A small preview made once. Decoding the full photo here on every composer redraw
    /// (each keystroke) cost a full-resolution decode per attachment.
    let thumbnail: UIImage?
    /// Pixel size of an image attachment, so its chat bubble has the right shape at once.
    let pixelSize: CGSize?
    var isImage: Bool { mimeType.hasPrefix("image/") }

    init(fileName: String, mimeType: String, data: Data) {
        self.fileName = fileName
        self.mimeType = mimeType
        self.data = data
        let image = mimeType.hasPrefix("image/")
        thumbnail = image ? Self.downsample(data, maxPixels: 192) : nil
        pixelSize = image ? Self.pixelSize(data) : nil
    }

    private static func pixelSize(_ data: Data) -> CGSize? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double
        else { return nil }
        // EXIF orientations 5-8 are rotated a quarter turn.
        let rotated = ((props[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        return rotated ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    private static func downsample(_ data: Data, maxPixels: Int) -> UIImage? {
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

/// The message bubble currently lifted for a reaction.
struct ReactionTarget: Equatable {
    let partID: String
    let text: String
    let isUser: Bool
}

/// Live state for one character: its session roster and the open conversation.
@MainActor
@Observable
final class GatewayChat {
    let connection: GatewayConnection
    let characterID: UUID
    /// The character's configured agent; nil means the gateway's default agent.
    let agentId: String?
    /// The gateway's default agent id (`agents.list` `defaultId`), looked up when `agentId` is nil.
    /// Without it, an unfiltered session list mixes every agent's main chat.
    private var defaultAgentId: String?
    var effectiveAgentId: String? { agentId ?? defaultAgentId }
    var sessions: [SessionRow] = []
    var selectedKey: String?
    /// The character's main conversation; other sessions (automations etc.) live under Activity.
    var mainKey: String?
    var onMainPreview: ((String?, Date?) -> Void)?
    var onAssistantReply: ((String, String?, String?) -> Void)?
    var onUserSent: (() -> Void)?
    var onDefaultAgent: ((String?) -> Void)?
    var messages: [ChatMessage] = []
    var isLoadingHistory = false
    /// True once initial sessions + history have loaded at least once on a live connection.
    private(set) var hasBootstrapped = false

    // Live run
    var runId: String?
    /// Raw in-flight reply text. No view reads it (only `liveBubbles`), so it isn't observed.
    @ObservationIgnored var streamingText = ""
    /// Completed bubbles revealed so far for the in-flight reply (paced so multi-bubble replies land naturally).
    var liveBubbles: [ReplySegment] = []
    var liveTools: [ToolCall] = []
    var statusLabel: String?
    var lastError: String?
    var optimisticUser: ChatMessage?
    var reactionTarget: ReactionTarget? {
        didSet {
            if oldValue?.partID != reactionTarget?.partID {
                lifts.move(from: oldValue?.partID, to: reactionTarget?.partID)
            }
        }
    }
    /// The bubble being replied to, quoted at the top of the next message.
    var replyTarget: ReplyTarget?
    /// Select mode: picked bubble ids (`ReplySegment` / text part ids).
    var isSelecting = false
    var selection: Set<String> = []
    /// A message to scroll to (pins, search), and the one briefly highlighted after the jump.
    var scrollTarget: String?
    var highlightedMessage: String?
    private var historyLimit = 80
    /// Which bubble is lifted, observable per bubble (see `LiftFlags`).
    @ObservationIgnored let lifts = LiftFlags()
    /// Set by `AppModel` for the character on screen; background chats refresh their roster lazily.
    @ObservationIgnored var isActive = false
    var commands: [SlashCommand] = []
    /// Whether the agent has the `mist-app` skill. Messages only carry the `[via mist app]` tag
    /// when it does; without the skill the tag would just be noise in the agent's prompt.
    var appSkill: AppSkill.Status = .unknown

    var isRunning: Bool { runId != nil || optimisticUser != nil || pendingFinal != nil }

    private struct PendingFinal {
        let text: String
        let parts: [MessagePart]
        let timestamp: Date
        let runId: String?
        let segments: [ReplySegment]
    }
    private var pendingFinal: PendingFinal?
    private var lastRevealAt: ContinuousClock.Instant?
    private var revealTask: Task<Void, Never>?

    private var listenerIds: [UUID] = []
    private var messageCache: [String: [ChatMessage]] = [:]
    private var rosterRefresh: Task<Void, Never>?
    private var bootstrapTask: Task<Void, Never>?

    init(connection: GatewayConnection, characterID: UUID, agentId: String?) {
        self.connection = connection
        self.characterID = characterID
        self.agentId = agentId
        if let agentId { appSkill = AppSkill.cachedStatus(gatewayID: connection.profile.id, agentId: agentId) }
        listenerIds.append(connection.onEvent { [weak self] name, payload in self?.handle(name, payload) })
        listenerIds.append(connection.onConnected { [weak self] in self?.scheduleBootstrap() })
    }

    var selectedTitle: String {
        sessions.first { $0.key == selectedKey }?.title ?? "Main chat"
    }

    var isViewingOther: Bool { selectedKey != nil && mainKey != nil && selectedKey != mainKey }
    var otherSessions: [SessionRow] { sessions.filter { $0.key != mainKey } }
    var mainSession: SessionRow? { sessions.first { $0.key == mainKey } }

    func reactionKey(_ partID: String) -> String {
        "\(characterID.uuidString)|\(selectedKey ?? "")|\(partID)"
    }

    // MARK: Loading

    /// Starts (or restarts) bootstrap, cancelling any earlier in-flight bootstrap so
    /// rapid reconnects can never race or clobber loading state.
    func scheduleBootstrap() {
        bootstrapTask?.cancel()
        bootstrapTask = Task { [weak self] in
            await self?.bootstrap()
        }
    }

    func refreshOnForeground() async {
        guard connection.state == .connected else { return }
        if !hasBootstrapped || selectedKey == nil {
            if !isLoadingHistory { scheduleBootstrap() }
        } else {
            await reloadHistory()
        }
    }

    func bootstrap() async {
        lastError = nil
        isLoadingHistory = messages.isEmpty
        defer {
            if !Task.isCancelled { isLoadingHistory = false }
        }
        if agentId == nil, defaultAgentId == nil,
           let r = try? await connection.request("agents.list", [:]) {
            guard !Task.isCancelled else { return }
            defaultAgentId = r["defaultId"]?.string
            onDefaultAgent?(defaultAgentId)
        }
        guard !Task.isCancelled else { return }
        await loadSessions(subscribe: true)
        guard !Task.isCancelled else { return }
        if selectedKey == nil || !sessions.contains(where: { $0.key == selectedKey }) {
            selectedKey = mainKey
        }
        if let key = selectedKey { await open(key) }
        guard !Task.isCancelled else { return }
        if selectedKey != nil, connection.state == .connected, lastError == nil {
            hasBootstrapped = true
        }
        await loadCommands()
        await refreshAppSkill()
    }

    func refreshAppSkill() async {
        guard let agent = effectiveAgentId else { return }
        if appSkill == .unknown { appSkill = AppSkill.cachedStatus(gatewayID: connection.profile.id, agentId: agent) }
        let s = await AppSkill.status(on: connection, agentId: agent)
        if s != appSkill { appSkill = s }
    }

    func loadCommands() async {
        var params: [String: JSONValue] = ["includeArgs": true]
        if let agentId = effectiveAgentId { params["agentId"] = .string(agentId) }
        if let mainKey { params["sessionKey"] = .string(mainKey) }
        if let r = try? await connection.request("commands.list", .object(params)) {
            var seen = Set<String>()
            commands = (r["commands"]?.array ?? []).compactMap(SlashCommand.init).filter { seen.insert($0.trigger).inserted }
        }
    }

    func loadSessions(subscribe: Bool = false) async {
        var params: [String: JSONValue] = ["limit": 60, "includeDerivedTitles": true, "includeLastMessage": true, "ownerFirst": true]
        if let agentId = effectiveAgentId { params["agentId"] = .string(agentId) }
        do {
            let result: JSONValue?
            if subscribe {
                let raw = try await connection.request("sessions.subscribe", .object(params))
                let list = raw["list"] ?? raw
                if (list["sessions"]?.array ?? []).isEmpty {
                    result = try await connection.request("sessions.list", .object(params))
                } else {
                    result = list
                }
            } else {
                result = try await connection.request("sessions.list", .object(params))
            }
            guard !Task.isCancelled else { return }
            sessions = (result?["sessions"]?.array ?? []).compactMap(SessionRow.init)
            let agent = effectiveAgentId
            let main = sessions.first { $0.isMain && (agent == nil || $0.key.hasPrefix("agent:\(agent!):")) }
                ?? sessions.first { $0.isMain && agent == nil && $0.key == "agent:main:main" }
            mainKey = main?.key ?? agent.map { "agent:\($0):main" } ?? sessions.first?.key
            if let main {
                onMainPreview?(main.preview.map { MessageText.previewText($0) }, main.updatedAt)
            }
            lastError = nil
        } catch {
            guard !Task.isCancelled else { return }
            lastError = error.localizedDescription
        }
    }

    /// Opens a session. Reopening the current one (after a reconnect or returning to the app)
    /// refreshes in place instead of blanking the list; switching shows that session's last
    /// loaded messages straight away while it refreshes.
    func open(_ key: String) async {
        let old = selectedKey
        if old != key {
            if let old { messageCache[old] = messages }
            selectedKey = key
            reactionTarget = nil
            endSelecting()
            historyLimit = 80
            clearLive()
            optimisticUser = nil
            messages = messageCache[key] ?? []
            if let old { _ = try? await connection.request("sessions.messages.unsubscribe", ["key": .string(old)]) }
        }
        lastError = nil
        isLoadingHistory = messages.isEmpty
        defer { if !Task.isCancelled { isLoadingHistory = false } }
        _ = try? await connection.request("sessions.messages.subscribe", ["key": .string(key)])
        guard !Task.isCancelled else { return }
        await reloadHistory()
    }

    /// Stops listening; used when the chat is replaced (its connection may live on for others).
    func detach() {
        for id in listenerIds { connection.removeListener(id) }
        listenerIds = []
        rosterRefresh?.cancel()
        bootstrapTask?.cancel()
        revealTask?.cancel()
    }

    func reloadHistory() async {
        guard let key = selectedKey else { return }
        do {
            let h = try await connection.request("chat.history", ["sessionKey": .string(key), "limit": .number(Double(historyLimit)), "maxChars": 8000])
            // The user switched sessions while this was loading.
            guard !Task.isCancelled, key == selectedKey else { return }
            // Parsing a long transcript runs its regexes over every message; keep it off the main thread.
            let rows = h["messages"]?.array ?? []
            var fresh = await Task.detached(priority: .userInitiated) { TranscriptParser.parse(rows) }.value
            guard !Task.isCancelled, key == selectedKey else { return }
            // Keep locally committed messages the server copy doesn't have yet, so a reply never
            // blinks out while history catches up.
            let recent = fresh.suffix(12).map(\.plainText)
            var pending: [ChatMessage] = []
            for m in messages where m.id.hasPrefix("local-") || m.id.hasPrefix("pending-") {
                // A reply from a run the server already has: use whichever copy is complete. OpenClaw
                // writes a TTS reply's text first and attaches the audio later, and older gateways
                // keep only the audio, so the server copy can briefly (or forever) lack a part the
                // live reply showed. Swapping in place keeps its spot in the conversation.
                if let run = m.runId, let i = fresh.lastIndex(where: { $0.runId == run && $0.role == m.role }) {
                    if !Self.covers(fresh[i], m) { fresh[i] = m }
                    continue
                }
                if !m.plainText.isEmpty && recent.contains(where: { $0.contains(m.plainText) }) { continue }
                pending.append(m)
            }
            fresh.append(contentsOf: pending)
            if pendingFinal != nil {
                clearLive()
                optimisticUser = nil
            }
            if fresh != messages { messages = fresh }
            lastError = nil
            hasBootstrapped = true
            if let run = h["inFlightRun"], let id = run["runId"]?.string {
                runId = id
                streamingText = run["text"]?.string ?? ""
                liveBubbles = ReplySegmenter.completedLive(streamingText)
                lastRevealAt = liveBubbles.isEmpty ? nil : .now
                setStatus("is working")
            }
        } catch {
            guard !Task.isCancelled else { return }
            lastError = error.localizedDescription
        }
    }

    func openMain() async {
        if let mainKey, mainKey != selectedKey { await open(mainKey) }
    }

    // MARK: Local extras (drafts, pins, select, jump)

    /// Pins, deletions and reactions for the open session.
    var conversationKey: String { "\(characterID.uuidString)|\(selectedKey ?? "")" }

    /// The main chat's draft is shared with the drawer row, so it uses a fixed key.
    var draftKey: String { "\(characterID.uuidString)|\(isViewingOther ? selectedKey ?? "" : "main")" }

    static func mainDraftKey(_ characterID: UUID) -> String { "\(characterID.uuidString)|main" }

    func beginSelecting(_ partID: String) {
        reactionTarget = nil
        selection = [partID]
        isSelecting = true
    }

    func endSelecting() {
        isSelecting = false
        selection = []
    }

    func toggleSelected(_ partID: String) {
        if selection.contains(partID) { selection.remove(partID) } else { selection.insert(partID) }
    }

    /// Scrolls to the message holding a bubble (`<rowId>-<n>`, optionally `#<segment>`).
    func jump(toPart partID: String) {
        let base = partID.split(separator: "#").first.map(String.init) ?? partID
        if let m = messages.first(where: { $0.parts.contains { $0.id == base } }) { flash(m.id) }
    }

    /// Scrolls to a transcript row (a `sessions.search` hit), loading more history if it's
    /// older than what's loaded.
    func jump(toRow rowID: String) async {
        func find() -> ChatMessage? {
            messages.first { m in m.parts.contains { $0.id.hasPrefix(rowID + "-") } }
        }
        if let m = find() { flash(m.id); return }
        guard historyLimit < 600 else { return }
        historyLimit = 600
        await reloadHistory()
        if let m = find() { flash(m.id) }
    }

    private func flash(_ messageID: String) {
        scrollTarget = messageID
        highlightedMessage = messageID
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            if self?.highlightedMessage == messageID { self?.highlightedMessage = nil }
        }
    }

    /// Starts a fresh session on the gateway (like `/new`): the agent forgets this chat.
    func clearConversation() async {
        guard let key = selectedKey else { return }
        do {
            _ = try await connection.request("sessions.reset", ["key": .string(key), "reason": "new"])
            ChatLocalStore.shared.clear(conversationKey)
            endSelecting()
            messages = []
            messageCache[key] = nil
            historyLimit = 80
            await reloadHistory()
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Sending

    func send(_ text: String, attachments: [PendingAttachment]) async {
        guard let key = selectedKey else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        if let final = pendingFinal { commitPendingFinal(final, reload: false) }
        lastError = nil

        for a in attachments {
            let limit = a.isImage ? connection.attachmentLimits.image : connection.attachmentLimits.file
            if a.data.count > limit {
                lastError = "\(a.fileName) is larger than this gateway allows (\(limit / 1_048_576) MB)"
                return
            }
        }

        var parts: [MessagePart] = attachments.map { a in
            guard a.isImage else { return .text(id: "pending-file-\(a.id)", "📎 \(a.fileName)") }
            SentImages.shared.add(a)
            return .image(id: a.id.uuidString, ImageRef(caption: a.fileName, localID: a.id,
                                                         width: a.pixelSize.map { Double($0.width) },
                                                         height: a.pixelSize.map { Double($0.height) },
                                                         sizeBytes: a.data.count))
        }
        if !trimmed.isEmpty { parts.append(.text(id: "pending-text", trimmed)) }
        optimisticUser = ChatMessage(id: "pending-\(UUID())", role: .user, parts: parts, timestamp: .now)
        setStatus("is thinking")

        let att: [JSONValue] = attachments.map {
            ["type": .string($0.isImage ? "image" : "file"), "mimeType": .string($0.mimeType),
             "fileName": .string($0.fileName), "content": .string($0.data.base64EncodedString()),
             "sizeBytes": .number(Double($0.data.count))]
        }
        // Commands go through untagged so the gateway still parses them.
        let tagged = appSkill.isPresent && !trimmed.hasPrefix("/")
        var params: [String: JSONValue] = [
            "sessionKey": .string(key),
            "message": .string(tagged ? "\(MessageText.viaTag)\(trimmed.hasPrefix(">") ? "\n" : " ")\(trimmed)" : trimmed),
            "idempotencyKey": .string(UUID().uuidString),
        ]
        if !att.isEmpty { params["attachments"] = .array(att) }
        do {
            let r = try await connection.request("chat.send", .object(params), timeout: .seconds(120))
            if let id = r["runId"]?.string { runId = id }
            onUserSent?()
        } catch {
            optimisticUser = nil
            statusLabel = nil
            lastError = error.localizedDescription
        }
    }

    func stop() async {
        guard let key = selectedKey else { return }
        var p: [String: JSONValue] = ["sessionKey": .string(key)]
        if let runId { p["runId"] = .string(runId) }
        _ = try? await connection.request("chat.abort", .object(p))
    }

    // MARK: Events

    private func matches(_ payload: JSONValue) -> Bool {
        guard let key = selectedKey, let k = payload["sessionKey"]?.string else { return false }
        return k == key || k.hasSuffix(":" + key) || key.hasSuffix(":" + k)
    }

    private func handle(_ name: String, _ p: JSONValue) {
        switch name {
        case "chat":
            guard matches(p) else {
                if p["state"]?.string == "final",
                   let key = p["sessionKey"]?.string,
                   let session = sessions.first(where: { $0.key == key || key.hasSuffix(":" + $0.key) || $0.key.hasSuffix(":" + key) }) {
                    let text = TranscriptParser.text(of: p["message"])
                    if !text.isEmpty, TranscriptParser.isAgentReply(p["message"], text: text) {
                        onAssistantReply?(text, session.key, session.title)
                    }
                }
                return
            }
            if let id = p["runId"]?.string {
                if let final = pendingFinal, final.runId != id {
                    commitPendingFinal(final, reload: false)
                }
                // Every event carries the run id; only write it when it changes, so the screen
                // isn't re-rendered for each event.
                if runId != id { runId = id }
            }
            switch p["state"]?.string {
            case "status":
                setStatus(Self.phaseLabel(p["phase"]?.string))
            case "delta":
                let full = (p["message"] != nil && p["message"] != .null) ? TranscriptParser.text(of: p["message"]) : nil
                let next: String
                var appended: String?
                if let full { next = full }
                else if p["replace"]?.bool == true { next = p["deltaText"]?.string ?? "" }
                else {
                    appended = p["deltaText"]?.string ?? ""
                    next = streamingText + appended!
                }
                // The gateway ends a stream with an empty `replace` just before `final`; keep
                // what's on screen instead of flashing back to the typing dots.
                if !streamingText.isEmpty && next.allSatisfy(\.isWhitespace) { break }
                // Re-segmenting the whole reply on every token made long replies quadratic;
                // only do it when this token could have finished a bubble.
                let resegment = Self.mayFinishBubble(old: streamingText, new: next, appended: appended)
                streamingText = next
                setStatus("is typing")
                if resegment { scheduleReveal() }
            case "final":
                enqueueFinal(p["message"])
            case "aborted", "error":
                if p["state"]?.string == "error" { lastError = p["errorMessage"]?.string ?? "The run failed" }
                Task {
                    await reloadHistory()
                    clearLive()
                    optimisticUser = nil
                }
            default: break
            }
        case "agent":
            guard p["stream"]?.string == "tool", let runId, p["runId"]?.string == runId else { return }
            applyTool(p["data"] ?? .null)
        case "session.tool":
            guard matches(p) else { return }
            applyTool(p["data"] ?? .null)
        case "sessions.changed", "socket.drain":
            // Every chat on this gateway hears these; skip changes to another agent's sessions.
            if let k = p["sessionKey"]?.string ?? p["key"]?.string, let agent = effectiveAgentId,
               k.hasPrefix("agent:"), !k.hasPrefix("agent:\(agent):") { return }
            rosterRefresh?.cancel()
            // Background characters only need their drawer preview, so they refresh less eagerly.
            let delay: Duration = isActive ? .milliseconds(600) : .seconds(4)
            rosterRefresh = Task {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await loadSessions()
            }
        default: break
        }
    }

    /// Hands the `final` event to the bubble pacer so multi-bubble replies land one by one
    /// with a natural typing pause instead of jumping onto screen all at once.
    private func enqueueFinal(_ message: JSONValue?) {
        let baseID = "local-\(runId ?? UUID().uuidString)"
        let parsedParts = message.map { TranscriptParser.parts(of: $0, baseID: baseID) } ?? []
        let text = message.map { TranscriptParser.text(of: $0) } ?? streamingText
        let parts: [MessagePart]
        if !parsedParts.isEmpty {
            parts = parsedParts
        } else if !text.isEmpty {
            parts = [.text(id: "\(baseID)-0", text)]
        } else {
            parts = []
        }
        let ts = message?["timestamp"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) } ?? .now
        if !text.isEmpty, TranscriptParser.isAgentReply(message, text: text) {
            onAssistantReply?(text, selectedKey, selectedTitle)
        }
        let cleaned = MessageText.cleanAssistant(text).0
        var segments = cleaned.isEmpty ? [] : ReplySegmenter.split(cleaned, baseID: "live")
        // Same order as the committed parts: spoken replies lead with the voice note.
        let voiceFirst = message.flatMap(TranscriptParser.spokenText(of:)) != nil
        let voices: [ReplySegment] = parts.enumerated().compactMap { i, part in
            guard case .audio(_, let url, _, let transcript) = part else { return nil }
            return .voice(id: "live-audio-\(i)", VoiceNotePayload(text: transcript, gatewayPath: url))
        }
        segments = voiceFirst ? voices + segments : segments + voices
        let final = PendingFinal(text: text, parts: parts, timestamp: ts, runId: runId, segments: segments)
        let prefixMatches = liveBubbles.indices.allSatisfy { i in
            i < segments.count && Self.sameContent(liveBubbles[i], segments[i])
        }
        if !prefixMatches || (segments.count <= liveBubbles.count + 1 && lastRevealAt == nil) {
            commitPendingFinal(final)
            return
        }
        pendingFinal = final
        scheduleReveal()
    }

    private static func sameContent(_ a: ReplySegment, _ b: ReplySegment) -> Bool {
        switch (a, b) {
        case (.text(_, let x), .text(_, let y)): return x == y
        case (.voice(_, let x), .voice(_, let y)): return x == y
        case (.component(_, let x), .component(_, let y)): return x == y
        default: return false
        }
    }

    /// Whether the server's copy of a reply shows everything the local copy did: a voice note
    /// (audio, or a `[[tts:text]]` block) and any text bubbles around it.
    private static func covers(_ server: ChatMessage, _ local: ChatMessage) -> Bool {
        let s = visibleKinds(server), l = visibleKinds(local)
        return (s.voice || !l.voice) && (s.text || !l.text)
    }

    private static func visibleKinds(_ message: ChatMessage) -> (voice: Bool, text: Bool) {
        var voice = false, text = false
        for part in message.parts {
            switch part {
            case .audio: voice = true
            case .text(_, let raw):
                for seg in ReplySegmenter.split(MessageText.cleanAssistant(raw).0, baseID: "kinds") {
                    switch seg {
                    case .voice: voice = true
                    case .text(_, let s):
                        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty, t.caseInsensitiveCompare("Audio reply") != .orderedSame { text = true }
                    default: text = true
                    }
                }
            case .image: text = true
            default: break
            }
        }
        return (voice, text)
    }

    /// Commits the finished reply into `messages` (no gap while history reloads),
    /// then refreshes history quietly so ids and anything from other clients line up.
    private func commitPendingFinal(_ final: PendingFinal, reload: Bool = true) {
        var added: [ChatMessage] = []
        if let u = optimisticUser { added.append(u) }
        if !final.parts.isEmpty {
            let id = "local-\(final.runId ?? UUID().uuidString)"
            let existing = messages.first { $0.id == id }
            var mergedParts = final.parts

            // If OpenClaw fires a second `final` for the same run without the audio/TTS part
            // (e.g. a stripped text-only follow-up), keep any voice note from the first `final`
            // instead of dropping it.
            if let existing {
                let newHasAudio = mergedParts.contains { if case .audio = $0 { true } else { false } }
                let newHasTtsTag = mergedParts.contains {
                    if case .text(_, let t) = $0 { return t.localizedCaseInsensitiveContains("[[tts") }
                    return false
                }
                if !newHasAudio && !newHasTtsTag {
                    let oldAudio = existing.parts.filter { if case .audio = $0 { true } else { false } }
                    if !oldAudio.isEmpty {
                        mergedParts.insert(contentsOf: oldAudio, at: 0)
                    } else if let oldText = existing.parts.first(where: {
                        if case .text(_, let t) = $0 { return t.localizedCaseInsensitiveContains("[[tts") }
                        return false
                    }) {
                        // Preserve the richer raw reply that included the [[tts:text]] block.
                        mergedParts = [oldText]
                    }
                }
                messages.removeAll { $0.id == id }
            }

            added.append(ChatMessage(id: id, role: .assistant, parts: mergedParts, timestamp: final.timestamp, runId: final.runId))
        }
        if !added.isEmpty {
            // Only the new rows (and the user message a `[[react:…]]` attaches to) need cleaning;
            // the rest are already clean.
            let tail = messages.lastIndex { $0.role == .user } ?? messages.endIndex
            messages = Array(messages[..<tail]) + TranscriptParser.clean(Array(messages[tail...]) + added)
        }
        clearLive()
        optimisticUser = nil
        if reload { Task { await reloadHistory() } }
    }

    private func availableLiveBubbles() -> [ReplySegment] {
        if let pendingFinal { return pendingFinal.segments }
        return ReplySegmenter.completedLive(streamingText)
    }

    private func scheduleReveal() {
        guard revealTask == nil else { return }
        revealTask = Task { @MainActor [weak self] in
            defer { self?.revealTask = nil }
            while let self, !Task.isCancelled {
                if let final = self.pendingFinal {
                    let target = final.segments
                    if target.count <= self.liveBubbles.count {
                        self.commitPendingFinal(final)
                        return
                    }
                    if let last = self.lastRevealAt {
                        let delay = Self.pacingDelay(for: target[self.liveBubbles.count])
                        let elapsed = ContinuousClock.now - last
                        if elapsed < delay {
                            self.setStatus("is typing")
                            try? await Task.sleep(for: delay - elapsed)
                            guard !Task.isCancelled else { return }
                        }
                    }
                    guard let currentFinal = self.pendingFinal else { return }
                    let currentTarget = currentFinal.segments
                    if self.liveBubbles.count + 1 >= currentTarget.count {
                        self.commitPendingFinal(currentFinal)
                        return
                    } else {
                        self.liveBubbles.append(currentTarget[self.liveBubbles.count])
                        self.lastRevealAt = .now
                        self.setStatus("is typing")
                        continue
                    }
                }

                let target = self.availableLiveBubbles()
                guard target.count > self.liveBubbles.count else { return }
                let nextSeg = target[self.liveBubbles.count]
                if let last = self.lastRevealAt {
                    let delay = Self.pacingDelay(for: nextSeg)
                    let elapsed = ContinuousClock.now - last
                    if elapsed < delay {
                        try? await Task.sleep(for: delay - elapsed)
                        guard !Task.isCancelled else { return }
                    }
                }
                if self.pendingFinal != nil { continue }
                let fresh = self.availableLiveBubbles()
                guard fresh.count > self.liveBubbles.count else { return }
                self.liveBubbles.append(fresh[self.liveBubbles.count])
                self.lastRevealAt = .now
            }
        }
    }

    /// Whether new streamed text could change which bubbles are complete. Bubble, list and fence
    /// boundaries are decided by line breaks and the first few characters of a line, so text
    /// added past the start of the current line can't finish a bubble. Every newline and the
    /// `final` event still re-segment, so nothing is ever missed, at most held until the next line.
    nonisolated static func mayFinishBubble(old: String, new: String, appended: String?) -> Bool {
        let added: Substring.UTF8View
        if let appended {
            added = appended[...].utf8
        } else {
            guard new.utf8.count >= old.utf8.count, new.utf8.starts(with: old.utf8) else { return true }
            added = new[...].utf8.dropFirst(old.utf8.count)
        }
        if added.contains(where: { $0 == 10 || $0 == 13 }) { return true }
        let lineStart = old.lastIndex(where: \.isNewline).map { old.index(after: $0) } ?? old.startIndex
        return old[lineStart...].drop(while: \.isWhitespace).prefix(lineHead).count < lineHead
    }

    /// Characters at the start of a line that can affect segmentation (`- `, `12. `, a fence and its language).
    nonisolated static let lineHead = 16

    private static func pacingDelay(for segment: ReplySegment) -> Duration {
        baseDelay(for: segment) * AppSettings.shared.replyPacing.scale
    }

    private static func baseDelay(for segment: ReplySegment) -> Duration {
        switch segment {
        case .text(_, let text):
            let ms = min(1050, 500 + text.count * 4)
            return .milliseconds(ms)
        case .component, .voice:
            return .milliseconds(700)
        case .building, .buildingVoice, .invalid:
            return .milliseconds(500)
        }
    }

    private func applyTool(_ d: JSONValue) {
        let id = d["toolCallId"]?.string ?? d["id"]?.string ?? UUID().uuidString
        let name = d["name"]?.string ?? d["tool"]?.string ?? "tool"
        let phase = d["phase"]?.string ?? "start"
        var call = liveTools.first { $0.id == id } ?? ToolCall(id: id, name: name)
        if let args = d["args"] ?? d["arguments"], args != .null {
            call.arguments = args
            call.title = args["title"]?.string ?? call.title
        }
        call.isRunning = !(phase == "result" || phase == "end" || phase == "error")
        if let r = d["result"] ?? d["partialResult"] { call.result = TranscriptParser.resultText(r["content"] ?? r) }
        call.isError = d["isError"]?.bool ?? (phase == "error")
        if let i = liveTools.firstIndex(where: { $0.id == id }) { liveTools[i] = call } else { liveTools.append(call) }
        setStatus("is working")
    }

    private func clearLive() {
        revealTask?.cancel()
        revealTask = nil
        pendingFinal = nil
        lastRevealAt = nil
        runId = nil
        streamingText = ""
        liveBubbles = []
        liveTools = []
        statusLabel = nil
    }

    private func setStatus(_ label: String?) {
        if statusLabel != label { statusLabel = label }
    }

    static func phaseLabel(_ phase: String?) -> String {
        switch phase {
        case "preparing_context": return "Gathering context"
        case "starting_model": return "is thinking"
        case "preparing_workspace", "creating_worktree", "naming_worktree": return "Preparing workspace"
        case "running_setup", "provisioning_environment": return "Setting up"
        default: return "is working"
        }
    }
}

/// One observable flag per bubble for "lifted into the reaction picker". Bubbles read only their
/// own flag, so a long-press redraws two bubbles instead of every row in the chat.
@MainActor
final class LiftFlags {
    @Observable
    final class Flag {
        var isOn = false
    }

    private var flags: [String: Flag] = [:]

    func flag(_ partID: String) -> Flag {
        if let f = flags[partID] { return f }
        let f = Flag()
        flags[partID] = f
        return f
    }

    func move(from old: String?, to new: String?) {
        if let old { flags[old]?.isOn = false }
        if let new { flag(new).isOn = true }
    }
}
