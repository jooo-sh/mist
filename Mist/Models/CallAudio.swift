import AVFoundation
import CoreAudio
import Speech

/// Levels and counters shared between the audio render thread and the main actor.
final class CallMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var _mic: Float = 0
    private var _out: Float = 0
    private var _muted = false
    private var _fedSeconds: Double = 0

    var mic: Float { lock.withLock { _mic } }
    var out: Float { lock.withLock { _out } }
    var muted: Bool {
        get { lock.withLock { _muted } }
        set { lock.withLock { _muted = newValue } }
    }
    /// Seconds of audio handed to the speech analyzer so far, its timeline.
    var fedSeconds: Double { lock.withLock { _fedSeconds } }

    func setMic(_ v: Float) { lock.withLock { _mic = v } }
    func setOut(_ v: Float) { lock.withLock { _out = v } }
    func addFed(_ s: Double) { lock.withLock { _fedSeconds += s } }

    /// 0…1 loudness of a buffer's first channel (-50 dB…-10 dB).
    static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += data[i] * data[i] }
        let db = 20 * log10(max(sqrt(sum / Float(n)), 1e-7))
        return min(1, max(0, (db + 50) / 40))
    }
}

/// Converts microphone buffers to the analyzer's format and feeds them in, off the main thread.
/// Muted audio is fed as silence so the analyzer's timeline stays continuous.
private final class MicPipe: @unchecked Sendable {
    let converter: AVAudioConverter
    let target: AVAudioFormat
    let input: AsyncStream<AnalyzerInput>.Continuation
    let meter: CallMeter

    init?(from: AVAudioFormat, to: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation, meter: CallMeter) {
        guard let c = AVAudioConverter(from: from, to: to) else { return nil }
        converter = c
        target = to
        self.input = input
        self.meter = meter
    }

    func process(_ buffer: AVAudioPCMBuffer) {
        let muted = meter.muted
        meter.setMic(muted ? 0 : CallMeter.level(buffer))
        guard let out = CallAudio.convert(buffer, with: converter, to: target, endOfStream: false), out.frameLength > 0 else { return }
        if muted {
            for b in UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList) {
                if let p = b.mData { memset(p, 0, Int(b.mDataByteSize)) }
            }
        }
        meter.addFed(Double(out.frameLength) / target.sampleRate)
        input.yield(AnalyzerInput(buffer: out))
    }
}

/// One audio engine for the whole call: the microphone with voice processing (echo
/// cancellation, so the character's voice doesn't interrupt itself) and a player for speech.
@MainActor
final class CallAudio {
    let meter = CallMeter()
    /// Speech is mixed at this format; synthesized and downloaded audio is converted to it.
    nonisolated static let playFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var pipe: MicPipe?
    private var analyzerFormat: AVAudioFormat?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var configObserver: NSObjectProtocol?
    /// The route or input format changed and the engine was rebuilt; queued speech was dropped.
    var onRestart: (() -> Void)?

    struct NoMicrophone: LocalizedError {
        var errorDescription: String? { "No microphone is available" }
    }

    func start(analyzerFormat: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation) throws {
        self.analyzerFormat = analyzerFormat
        self.input = input
        engine.attach(player)
        try engine.inputNode.setVoiceProcessingEnabled(true)
        engine.connect(player, to: engine.mainMixerNode, format: Self.playFormat)
        let meter = meter
        player.installTap(onBus: 0, bufferSize: 1024, format: Self.playFormat) { buffer, _ in
            meter.setOut(CallMeter.level(buffer))
        }
        try installMicTap()
        engine.prepare()
        try engine.start()
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        }
    }

    func stop() {
        guard engine.attachedNodes.contains(player) else { return }
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        player.stop()
        engine.inputNode.removeTap(onBus: 0)
        player.removeTap(onBus: 0)
        engine.stop()
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        pipe = nil
    }

    private func installMicTap() throws {
        let node = engine.inputNode
        node.removeTap(onBus: 0)
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let analyzerFormat, let input,
              let pipe = MicPipe(from: format, to: analyzerFormat, input: input, meter: meter) else { throw NoMicrophone() }
        self.pipe = pipe
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in pipe.process(buffer) }
    }

    private func restart() {
        player.stop()
        engine.stop()
        try? installMicTap()
        engine.prepare()
        try? engine.start()
        onRestart?()
    }

    /// Plays one buffer in `playFormat` and returns when it has finished or playback was stopped.
    func play(_ buffer: AVAudioPCMBuffer) async {
        if !engine.isRunning { try? engine.start() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in c.resume() }
            if !player.isPlaying { player.play() }
        }
    }

    func stopPlayback() {
        player.stop()
        meter.setOut(0)
    }

    // MARK: Conversion

    nonisolated static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat,
                                    endOfStream: Bool) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = endOfStream ? .endOfStream : .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }

    /// Joins buffers of any formats into one `playFormat` buffer.
    nonisolated static func joined(_ buffers: [AVAudioPCMBuffer]) -> AVAudioPCMBuffer? {
        var parts: [AVAudioPCMBuffer] = []
        var converters: [String: AVAudioConverter] = [:]
        for b in buffers where b.frameLength > 0 {
            if b.format == playFormat { parts.append(b); continue }
            let key = b.format.description
            guard let c = converters[key] ?? AVAudioConverter(from: b.format, to: playFormat) else { continue }
            converters[key] = c
            if let out = convert(b, with: c, to: playFormat, endOfStream: false) { parts.append(out) }
        }
        let total = parts.reduce(0) { $0 + $1.frameLength }
        guard total > 0, let out = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: total),
              let dst = out.floatChannelData?[0] else { return nil }
        var offset = 0
        for p in parts {
            guard let src = p.floatChannelData?[0] else { continue }
            dst.advanced(by: offset).update(from: src, count: Int(p.frameLength))
            offset += Int(p.frameLength)
        }
        out.frameLength = AVAudioFrameCount(offset)
        return out
    }

    /// Decodes an audio file (mp3, m4a, ogg, wav) into one `playFormat` buffer.
    nonisolated static func decode(_ url: URL) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: url),
              let src = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: src)) != nil,
              let c = AVAudioConverter(from: src.format, to: playFormat) else { return nil }
        return convert(src, with: c, to: playFormat, endOfStream: true)
    }
}

// MARK: - Speech synthesis

enum CallVoice: String {
    /// `AVSpeechSynthesizer` with the best installed voice.
    case device
    /// The gateway's own text to speech (`tts.speak`), e.g. ElevenLabs.
    case gateway

    static func saved(for characterID: UUID) -> CallVoice {
        UserDefaults.standard.string(forKey: key(characterID)).flatMap(CallVoice.init) ?? .device
    }

    func save(for characterID: UUID) {
        UserDefaults.standard.set(rawValue, forKey: Self.key(characterID))
    }

    private static func key(_ id: UUID) -> String { "call.voice.\(id.uuidString)" }
}

enum CallSynth {
    /// The best installed voice for a language: premium, then enhanced, then default, preferring
    /// the exact region.
    static func bestVoice(for locale: Locale) -> AVSpeechSynthesisVoice? {
        let id = locale.identifier(.bcp47)
        let lang = locale.language.languageCode?.identifier ?? "en"
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(lang) }
        func rank(_ v: AVSpeechSynthesisVoice) -> Int {
            let q: Int = switch v.quality {
            case .premium: 3
            case .enhanced: 2
            default: 1
            }
            return q * 2 + (v.language == id ? 1 : 0)
        }
        return candidates.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: id)
    }

    /// Renders text on device into one buffer, without playing it.
    @MainActor
    static func onDevice(_ text: String, voice: AVSpeechSynthesisVoice?) async -> AVAudioPCMBuffer? {
        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var buffers: [AVAudioPCMBuffer] = []
            var done = false
        }
        let synth = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        let collector = Collector()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            synth.write(utterance) { buffer in
                let pcm = buffer as? AVAudioPCMBuffer
                let finished: Bool = collector.lock.withLock {
                    guard !collector.done else { return false }
                    if let pcm, pcm.frameLength > 0 {
                        // The synthesizer reuses its buffers, so keep a copy.
                        if let copy = AVAudioPCMBuffer(pcmFormat: pcm.format, frameCapacity: pcm.frameLength) {
                            copy.frameLength = pcm.frameLength
                            for (d, s) in zip(UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList),
                                              UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)) {
                                if let dm = d.mData, let sm = s.mData { memcpy(dm, sm, Int(min(d.mDataByteSize, s.mDataByteSize))) }
                            }
                            collector.buffers.append(copy)
                        }
                        return false
                    }
                    collector.done = true
                    return true
                }
                if finished { c.resume() }
            }
        }
        _ = synth
        return await Task.detached { CallAudio.joined(collector.buffers) }.value
    }

    /// Asks the gateway to speak text with its configured voice.
    @MainActor
    static func gateway(_ text: String, connection: GatewayConnection) async throws -> AVAudioPCMBuffer? {
        let res = try await connection.request("tts.speak", ["text": .string(text)], timeout: .seconds(45))
        guard let b64 = res["audioBase64"]?.string, let data = Data(base64Encoded: b64), !data.isEmpty else {
            throw GatewayError(code: "TTS_EMPTY", message: "Gateway returned no audio", details: nil)
        }
        let ext = res["fileExtension"]?.string?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) ?? "mp3"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("call-\(UUID().uuidString).\(ext.isEmpty ? "mp3" : ext)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return await Task.detached { CallAudio.decode(url) }.value
    }
}

// MARK: - Spoken text

enum SpokenText {
    /// Turns a chat bubble into something worth saying aloud: no Markdown, code, links,
    /// directives or LaTeX syntax.
    static func clean(_ text: String) -> String {
        var t = text
        let rules: [(String, String)] = [
            (#"```[\s\S]*?(```|$)"#, " "),
            (#"\[\[[^\]]*\]\]"#, ""),
            (#"!\[[^\]]*\]\([^)]*\)"#, ""),
            (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),
            (#"<?https?://\S+>?"#, ""),
            (#"\\frac\{([^{}]*)\}\{([^{}]*)\}"#, "$1 over $2"),
            (#"\\sqrt\{([^{}]*)\}"#, "the square root of $1"),
            (#"\\(times|cdot)"#, " times "),
            (#"\\(leq?|le)\b"#, " less than or equal to "),
            (#"\\(geq?|ge)\b"#, " greater than or equal to "),
            (#"\\neq?\b"#, " not equal to "),
            (#"\\approx\b"#, " approximately "),
            (#"\^\{?2\}?"#, " squared"),
            (#"\^\{?3\}?"#, " cubed"),
            (#"\^"#, " to the power of "),
            (#"\\[a-zA-Z]+"#, ""),
            (#"\$+|\\[\[\]()]|[{}]"#, ""),
            (#"`([^`]*)`"#, "$1"),
            (#"(?m)^\s{0,3}#{1,6}\s*"#, ""),
            (#"(?m)^\s*>\s?"#, ""),
            (#"(?m)^\s*([-*+•]|\d+[.)])\s+"#, ""),
            (#"(?m)^\s*\|?[-:| ]{3,}\|?\s*$"#, ""),
            (#"\|"#, ", "),
            (#"\*\*|__|~~|\*"#, ""),
            (#"\s+"#, " "),
        ]
        for (pattern, template) in rules {
            t = t.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
