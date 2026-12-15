import AVFoundation
import CryptoKit
import SwiftUI

extension EnvironmentValues {
    /// Active gateway connection for components that need gateway RPCs (such as `tts.speak`).
    @Entry var gatewayConnection: GatewayConnection? = nil
}

/// A voice message payload parsed from `[[tts:text]]...[[/tts:text]]`, `[[tts]]`, an OpenClaw
/// `audio` content block (`/api/chat/media/outgoing/...`), or a `mist-ui` `"voice"` card.
struct VoiceNotePayload: Equatable, Hashable {
    let text: String?
    let url: URL?
    /// Relative path served by the connected OpenClaw gateway (e.g. `/api/chat/media/outgoing/.../full`).
    let gatewayPath: String?
    let caption: String?
    let duration: Double?

    init(text: String? = nil, url: URL? = nil, gatewayPath: String? = nil, caption: String? = nil, duration: Double? = nil) {
        let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = (trimmedText?.isEmpty == false) ? trimmedText : nil
        if let url {
            self.url = url
            self.gatewayPath = nil
        } else if let raw = gatewayPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if raw.hasPrefix("http://") || raw.hasPrefix("https://"), let parsed = URL(string: raw) {
                self.url = parsed
                self.gatewayPath = nil
            } else {
                self.url = nil
                self.gatewayPath = raw
            }
        } else {
            self.url = nil
            self.gatewayPath = nil
        }
        let trimmedCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.caption = (trimmedCaption?.isEmpty == false) ? trimmedCaption : nil
        self.duration = (duration ?? 0) > 0 ? duration : nil
    }

    init?(node: JSONValue) {
        let text = node.str("text") ?? node.str("transcript")
        let rawURL = node.str("url") ?? node.str("audio")
        let hasText = text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let hasURL = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        guard hasText || hasURL else { return nil }
        self.init(
            text: text,
            gatewayPath: rawURL,
            caption: node.str("caption") ?? node.str("title"),
            duration: node.num("duration")
        )
    }

    /// True when audio is already hosted (remote URL or gateway media path) and free to prefetch.
    var isPreGenerated: Bool { url != nil || gatewayPath != nil }

    /// Stable disk/memory cache key per gateway and content so replays never re-synthesize.
    func cacheKey(gatewayID: UUID?) -> String {
        let contentKey = url?.absoluteString ?? gatewayPath ?? text ?? ""
        let basis = "\(gatewayID?.uuidString ?? "local")|\(contentKey)"
        let digest = SHA256.hash(data: Data(basis.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Rough duration estimate (~150 wpm) shown before audio has been synthesized once.
    var estimatedDuration: Double {
        if let duration, duration > 0 { return duration }
        guard let text else { return 0 }
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        return max(1.5, Double(words) / 2.5)
    }

    /// Deterministic organic waveform bars used before the real audio is decoded.
    func placeholderSamples(count: Int = VoiceNoteStore.barCount) -> [Float] {
        let seedSource = text ?? gatewayPath ?? url?.absoluteString ?? "voice"
        var hash: UInt64 = 14695981039346656037
        for b in seedSource.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        var out: [Float] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            hash = hash &* 6364136223846793005 &+ 1442695040888963407
            let r = Float((hash >> 33) & 0xFFFF) / Float(0xFFFF)
            // Soft speech envelope: taper gently at the start and end.
            let t = Float(i) / Float(max(1, count - 1))
            let env = 0.35 + 0.65 * sin(t * .pi)
            let wave = 0.22 + 0.78 * (0.45 * r + 0.55 * abs(sin(Float(i) * 0.58 + r * 2.1)))
            out.append(min(1, max(0.14, wave * env)))
        }
        return out
    }
}

// MARK: - On-device cache & synthesis

@MainActor
final class VoiceNoteStore {
    static let shared = VoiceNoteStore()
    static let barCount = 36

    @Observable
    final class Entry {
        var fileURL: URL?
        var duration: Double?
        var samples: [Float]?
        var transcript: String?
        var isLoading = false
        var error: String?
    }

    private struct Meta: Codable {
        let ext: String
        let duration: Double
        let samples: [Float]
        var transcript: String?
    }

    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private let cacheDir: URL

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        cacheDir = base.appendingPathComponent("MistVoiceNotes", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    func entry(for key: String) -> Entry {
        if let existing = entries[key] { return existing }
        let e = Entry()
        // Hydrate immediately if already cached on disk.
        let metaURL = cacheDir.appendingPathComponent("\(key).json")
        if let data = try? Data(contentsOf: metaURL),
           let meta = try? JSONDecoder().decode(Meta.self, from: data) {
            let audioURL = cacheDir.appendingPathComponent("\(key).\(meta.ext)")
            if FileManager.default.fileExists(atPath: audioURL.path) {
                e.fileURL = audioURL
                e.duration = meta.duration
                e.samples = meta.samples
                e.transcript = meta.transcript
            }
        }
        entries[key] = e
        return e
    }

    /// Persists a transcript alongside a cached voice note (e.g. from the live `[[tts:text]]` reply
    /// before OpenClaw's history replaces it with an audio-only block).
    func saveTranscript(_ transcript: String, forKey key: String) {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let e = entry(for: key)
        e.transcript = trimmed
        let metaURL = cacheDir.appendingPathComponent("\(key).json")
        if let data = try? Data(contentsOf: metaURL),
           var meta = try? JSONDecoder().decode(Meta.self, from: data) {
            meta.transcript = trimmed
            if let encoded = try? JSONEncoder().encode(meta) {
                try? encoded.write(to: metaURL, options: .atomic)
            }
        }
    }

    func removeAll() {
        for t in inFlight.values { t.cancel() }
        inFlight.removeAll()
        entries.removeAll()
        try? FileManager.default.removeItem(at: cacheDir)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    /// Synthesizes or downloads the voice note once, caches it on disk, and extracts its real waveform.
    func ensureLoaded(key: String, payload: VoiceNotePayload, connection: GatewayConnection?) async -> URL? {
        let e = entry(for: key)
        if let url = e.fileURL, FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        if let running = inFlight[key] {
            return await running.value
        }

        e.isLoading = true
        e.error = nil

        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            defer {
                e.isLoading = false
                self.inFlight[key] = nil
            }
            do {
                let (data, ext) = try await self.fetchAudio(payload: payload, connection: connection)
                let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).isEmpty ? "mp3" : ext.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                let audioURL = self.cacheDir.appendingPathComponent("\(key).\(cleanExt)")
                try data.write(to: audioURL, options: .atomic)

                let analysis = await Self.analyzeAudio(at: audioURL, barCount: Self.barCount)
                let duration = analysis?.duration ?? payload.estimatedDuration
                let samples = analysis?.samples ?? payload.placeholderSamples(count: Self.barCount)

                let meta = Meta(ext: cleanExt, duration: duration, samples: samples, transcript: e.transcript ?? payload.text)
                if let metaData = try? JSONEncoder().encode(meta) {
                    let metaURL = self.cacheDir.appendingPathComponent("\(key).json")
                    try? metaData.write(to: metaURL, options: .atomic)
                }

                e.fileURL = audioURL
                e.duration = duration
                e.samples = samples
                if e.transcript == nil { e.transcript = payload.text }
                return audioURL
            } catch {
                e.error = error.localizedDescription
                return nil
            }
        }
        inFlight[key] = task
        return await task.value
    }

    private func fetchAudio(payload: VoiceNotePayload, connection: GatewayConnection?) async throws -> (Data, String) {
        if let gatewayPath = payload.gatewayPath {
            guard let connection, let base = connection.profile.httpBaseURL else {
                throw GatewayError(code: "DISCONNECTED", message: "Connect to a gateway to load voice notes", details: nil)
            }
            guard let resolved = URL(string: gatewayPath, relativeTo: base)?.absoluteURL else {
                throw URLError(.badURL)
            }
            var req = URLRequest(url: resolved)
            req.timeoutInterval = 30
            if let token = connection.profile.token {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw GatewayError(code: "HTTP_\(http.statusCode)", message: "Could not load voice note (\(http.statusCode))", details: nil)
            }
            let mime = (resp as? HTTPURLResponse)?.mimeType?.lowercased() ?? ""
            let ext = mime.contains("ogg") ? "ogg" : mime.contains("mp4") || mime.contains("m4a") ? "m4a" : mime.contains("wav") ? "wav" : "mp3"
            return (data, ext)
        }
        if let url = payload.url {
            var req = URLRequest(url: url)
            req.timeoutInterval = 30
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
            return (data, ext)
        }
        guard let text = payload.text else {
            throw GatewayError(code: "INVALID", message: "Voice message has no text or audio", details: nil)
        }
        guard let connection else {
            throw GatewayError(code: "DISCONNECTED", message: "Connect to a gateway to play voice notes", details: nil)
        }
        let res = try await connection.request("tts.speak", ["text": .string(text)], timeout: .seconds(45))
        guard let b64 = res["audioBase64"]?.string, let data = Data(base64Encoded: b64), !data.isEmpty else {
            throw GatewayError(code: "TTS_EMPTY", message: "Gateway returned no audio", details: nil)
        }
        let ext = res["fileExtension"]?.string ?? "mp3"
        return (data, ext)
    }

    /// Decodes PCM amplitudes off the main thread into normalized waveform bars + exact duration.
    private nonisolated static func analyzeAudio(at url: URL, barCount: Int) async -> (duration: Double, samples: [Float])? {
        await Task.detached(priority: .userInitiated) {
            guard let file = try? AVAudioFile(forReading: url) else { return nil }
            let format = file.processingFormat
            let totalFrames = AVAudioFrameCount(file.length)
            guard totalFrames > 0, format.sampleRate > 0 else { return nil }
            let duration = Double(totalFrames) / format.sampleRate

            let framesPerBar = max(1, Int(totalFrames) / max(1, barCount))
            let chunkFrames: AVAudioFrameCount = 8192
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
                return (duration, [])
            }

            var peaks = Array(repeating: Float(0), count: barCount)
            var frameOffset = 0
            while file.framePosition < file.length {
                do {
                    try file.read(into: buffer, frameCount: chunkFrames)
                } catch {
                    break
                }
                let readCount = Int(buffer.frameLength)
                guard readCount > 0, let channel = buffer.floatChannelData?[0] else { break }
                // Stride through samples for speed while keeping accurate bar peaks.
                let step = max(1, framesPerBar / 64)
                var i = 0
                while i < readCount {
                    let bar = min(barCount - 1, (frameOffset + i) / framesPerBar)
                    let amp = abs(channel[i])
                    if amp > peaks[bar] { peaks[bar] = amp }
                    i += step
                }
                frameOffset += readCount
            }

            let maxPeak = max(peaks.max() ?? 0.001, 0.001)
            // Apply mild power curve so quiet speech syllables remain visible alongside peaks.
            let normalized = peaks.map { p -> Float in
                let ratio = min(1, max(0, p / maxPeak))
                return max(0.12, pow(ratio, 0.65))
            }
            return (duration, normalized)
        }.value
    }
}

// MARK: - Playback

/// Plays one voice note at a time with smooth progress tracking, scrubbing, and speed control.
@MainActor
@Observable
final class VoiceNotePlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = VoiceNotePlayer()

    private(set) var activeKey: String?
    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var rate: Float = 1.0

    private var player: AVAudioPlayer?
    private var tickTask: Task<Void, Never>?

    private static let rates: [Float] = [1.0, 1.5, 2.0]

    func progress(for key: String) -> Double {
        guard activeKey == key, duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    func toggle(key: String, payload: VoiceNotePayload, connection: GatewayConnection?) {
        if activeKey == key, let player {
            if isPlaying {
                player.pause()
                isPlaying = false
                stopTicker()
                BackgroundKeepAlive.shared.mistAudioStopped()
            } else {
                PreviewPlayer.shared.stop()
                activateAudioSession()
                player.rate = rate
                player.play()
                isPlaying = true
                startTicker()
            }
            return
        }

        Task {
            guard let url = await VoiceNoteStore.shared.ensureLoaded(key: key, payload: payload, connection: connection) else {
                return
            }
            startPlaying(key: key, url: url)
        }
    }

    func seek(key: String, fraction: Double, payload: VoiceNotePayload, connection: GatewayConnection?) {
        let clamped = min(1, max(0, fraction))
        if activeKey == key, let player, duration > 0 {
            let target = clamped * duration
            player.currentTime = target
            currentTime = target
            return
        }
        // If already cached on disk, start at the scrubbed position.
        if let url = VoiceNoteStore.shared.entry(for: key).fileURL {
            startPlaying(key: key, url: url, startFraction: clamped)
        } else {
            toggle(key: key, payload: payload, connection: connection)
        }
    }

    func cycleRate() {
        let nextIndex = (Self.rates.firstIndex(of: rate).map { $0 + 1 } ?? 0) % Self.rates.count
        rate = Self.rates[nextIndex]
        if let player, isPlaying {
            player.rate = rate
        }
    }

    func stop() {
        stopTicker()
        player?.stop()
        player = nil
        activeKey = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        BackgroundKeepAlive.shared.mistAudioStopped()
    }

    private func startPlaying(key: String, url: URL, startFraction: Double = 0) {
        PreviewPlayer.shared.stop()
        stop()
        activateAudioSession()
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.enableRate = true
            p.rate = rate
            p.prepareToPlay()
            duration = p.duration
            if startFraction > 0, p.duration > 0 {
                p.currentTime = startFraction * p.duration
            }
            currentTime = p.currentTime
            player = p
            activeKey = key
            p.play()
            isPlaying = true
            startTicker()
        } catch {
            VoiceNoteStore.shared.entry(for: key).error = error.localizedDescription
        }
    }

    private func activateAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private func startTicker() {
        stopTicker()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, let p = self.player, self.isPlaying else { break }
                self.currentTime = p.currentTime
            }
        }
    }

    private func stopTicker() {
        tickTask?.cancel()
        tickTask = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.stopTicker()
            self.isPlaying = false
            self.currentTime = 0
            self.player?.currentTime = 0
            BackgroundKeepAlive.shared.mistAudioStopped()
        }
    }

    /// Another app took the audio over; keep the note where it was so it can be resumed.
    func pauseForInterruption() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
        stopTicker()
    }
}

// MARK: - UI

/// Native iOS voice message bubble with interactive waveform, scrubbing, speed control, and optional transcript.
struct VoiceNoteBubble: View {
    @Environment(\.characterColor) private var accent
    @Environment(\.gatewayConnection) private var connection

    let payload: VoiceNotePayload
    @State private var showTranscript = false
    @State private var scrubFraction: Double?

    private var player = VoiceNotePlayer.shared

    var body: some View {
        let key = payload.cacheKey(gatewayID: connection?.profile.id)
        let entry = VoiceNoteStore.shared.entry(for: key)
        let isActive = player.activeKey == key
        let isPlaying = isActive && player.isPlaying
        let totalDuration = (isActive && player.duration > 0) ? player.duration : (entry.duration ?? payload.estimatedDuration)
        let isEstimated = entry.duration == nil && payload.duration == nil && !(isActive && player.duration > 0)
        let progress = scrubFraction ?? (isActive ? player.progress(for: key) : 0)
        let samples = entry.samples ?? payload.placeholderSamples()
        let transcript = payload.text ?? entry.transcript

        VStack(alignment: .leading, spacing: 10) {
            if let caption = payload.caption {
                HStack(spacing: 5) {
                    Image(systemName: "waveform")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(accent)
                    Text(caption)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 12) {
                playButton(key: key, entry: entry, isPlaying: isPlaying)

                VStack(alignment: .leading, spacing: 6) {
                    waveformView(key: key, samples: samples, progress: progress, isPlaying: isPlaying)
                        .frame(height: 28)

                    HStack(spacing: 8) {
                        Text(timeLabel(isActive: isActive, progress: progress, total: totalDuration, estimated: isEstimated))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.secondaryText)
                            .contentTransition(.numericText())

                        Spacer(minLength: 4)

                        if isActive || entry.fileURL != nil {
                            Button {
                                Haptics.impact(.light)
                                player.cycleRate()
                            } label: {
                                Text(Self.rateLabel(player.rate))
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundStyle(isActive ? accent : Theme.secondaryText)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        (isActive ? accent.opacity(0.16) : Color.white.opacity(0.08)),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Playback speed \(Self.rateLabel(player.rate))")
                        }

                        if transcript != nil {
                            Button {
                                Haptics.impact(.light)
                                withAnimation(.snappy(duration: 0.25)) { showTranscript.toggle() }
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "text.quote")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(showTranscript ? "Hide" : "Text")
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .foregroundStyle(showTranscript ? accent : Theme.secondaryText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    (showTranscript ? accent.opacity(0.16) : Color.white.opacity(0.08)),
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(showTranscript ? "Hide transcript" : "Show transcript")
                        }
                    }
                }
            }

            if let error = entry.error {
                Button {
                    Haptics.impact()
                    player.toggle(key: key, payload: payload, connection: connection)
                } label: {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
                .buttonStyle(.plain)
            }

            if showTranscript, let transcript {
                Divider().overlay(Theme.hairline)
                Text(transcript)
                    .font(.system(size: max(13, Theme.chatFontSize - 2)))
                    .foregroundStyle(Theme.text.opacity(0.88))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 310, alignment: .leading)
        .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.hairline))
        .task(id: key) {
            // Pre-generated gateway/remote audio is free to prefetch so the real waveform and
            // exact duration appear immediately without re-synthesizing.
            if payload.isPreGenerated, entry.fileURL == nil, !entry.isLoading {
                _ = await VoiceNoteStore.shared.ensureLoaded(key: key, payload: payload, connection: connection)
            }
        }
    }

    private func playButton(key: String, entry: VoiceNoteStore.Entry, isPlaying: Bool) -> some View {
        Button {
            Haptics.impact(.light)
            player.toggle(key: key, payload: payload, connection: connection)
        } label: {
            ZStack {
                Circle()
                    .fill(accent)
                    .shadow(color: accent.opacity(0.28), radius: 8, y: 2)
                if entry.isLoading {
                    ProgressView()
                        .tint(Theme.accentText)
                        .scaleEffect(0.85)
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.accentText)
                        .offset(x: isPlaying ? 0 : 1.5)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 42, height: 42)
        }
        .buttonStyle(.plain)
        .disabled(entry.isLoading)
        .accessibilityLabel(isPlaying ? "Pause voice note" : "Play voice note")
    }

    private func waveformView(key: String, samples: [Float], progress: Double, isPlaying: Bool) -> some View {
        GeometryReader { geo in
            let count = max(1, samples.count)
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<count, id: \.self) { idx in
                    let barPos = Double(idx + 1) / Double(count)
                    let played = progress > 0 && barPos <= progress + (0.5 / Double(count))
                    let h = max(4, CGFloat(samples[idx]) * (geo.size.height - 2))
                    Capsule(style: .continuous)
                        .fill(played ? accent : Color.white.opacity(0.24))
                        .frame(maxWidth: .infinity)
                        .frame(height: h)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let frac = min(1, max(0, value.location.x / max(1, geo.size.width)))
                        scrubFraction = frac
                    }
                    .onEnded { value in
                        let frac = min(1, max(0, value.location.x / max(1, geo.size.width)))
                        scrubFraction = nil
                        Haptics.impact(.light)
                        player.seek(key: key, fraction: frac, payload: payload, connection: connection)
                    }
            )
        }
    }

    private func timeLabel(isActive: Bool, progress: Double, total: Double, estimated: Bool) -> String {
        if let scrub = scrubFraction, total > 0 {
            return "\(Self.format(scrub * total)) / \(Self.format(total))"
        }
        if isActive, player.currentTime > 0.05 {
            return "\(Self.format(player.currentTime)) / \(Self.format(total))"
        }
        if total <= 0 { return "Voice note" }
        return (estimated ? "~" : "") + Self.format(total)
    }

    private static func format(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private static func rateLabel(_ rate: Float) -> String {
        if abs(rate - 1.5) < 0.05 { return "1.5×" }
        if abs(rate - 2.0) < 0.05 { return "2×" }
        return "1×"
    }
}

/// Shown while a `[[tts:text]]...` voice note is still streaming in.
struct BuildingVoiceNote: View {
    @Environment(\.characterColor) private var accent
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(accent)
                .symbolEffect(.variableColor.iterative, isActive: true)
            Text("Voice message…")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.hairline))
        .opacity(pulse ? 0.65 : 1)
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { pulse = true } }
    }
}
