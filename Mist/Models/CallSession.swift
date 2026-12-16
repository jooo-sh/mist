import AVFoundation
import Speech
import UIKit

/// A live voice call with one character. Speech is transcribed on device; each finished turn is
/// sent as an ordinary chat message, and the reply's bubbles are spoken as they arrive.
@MainActor
@Observable
final class CallSession {
    enum Phase: Equatable {
        case preparing(String)
        case listening
        case thinking
        case speaking
        case ended(String?)
    }

    let chat: GatewayChat
    let characterID: UUID
    private(set) var phase: Phase = .preparing("Connecting…")
    /// Loudness of whoever is talking, 0…1, smoothed for the avatar.
    private(set) var level: Float = 0
    private(set) var isMuted = false
    private(set) var speakerOn = true
    private(set) var voice: CallVoice
    /// What the user is saying right now, or the line being spoken.
    private(set) var caption = ""
    private(set) var notice: String?

    var isActive: Bool {
        switch phase {
        case .listening, .thinking, .speaking: true
        default: false
        }
    }

    @ObservationIgnored private let audio = CallAudio()
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var input: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var resultsTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var synthVoice: AVSpeechSynthesisVoice?

    // Turn taking
    @ObservationIgnored private var finalText = ""
    @ObservationIgnored private var volatileText = ""
    @ObservationIgnored private var lastTextChange = ContinuousClock.now
    @ObservationIgnored private var lastLoud = ContinuousClock.now
    /// Analyzer time where the last turn was cut; later results for earlier audio are dropped.
    @ObservationIgnored private var cutoff: Double = 0

    // Replies
    @ObservationIgnored private var awaitingReply = false
    /// A turn is on its way to the gateway; its reply can't have finished yet.
    @ObservationIgnored private var sending = false
    @ObservationIgnored private var sentAt = Date.distantFuture
    @ObservationIgnored private var seenRuns: Set<String> = []
    @ObservationIgnored private var finished: Set<String> = []
    /// Speakable bubbles already queued, per run.
    @ObservationIgnored private var spoken: [String: Int] = [:]
    /// Runs the user talked over; the rest of them stays unspoken.
    @ObservationIgnored private var silenced: Set<String> = []
    @ObservationIgnored private var queue: [(text: String, audio: Task<AVAudioPCMBuffer?, Never>)] = []
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var playGeneration = 0

    /// Silence after speech that ends a turn.
    private static let endOfTurn: Duration = .milliseconds(1000)
    /// Prefix on messages sent from a call, so the agent answers in plain speech.
    static let tag = MessageText.callTag

    init(chat: GatewayChat, characterID: UUID) {
        self.chat = chat
        self.characterID = characterID
        voice = CallVoice.saved(for: characterID)
    }

    // MARK: Lifecycle

    func start() async {
        guard case .preparing = phase else { return }
        guard await AVAudioApplication.requestRecordPermission() else {
            return end("Allow microphone access for Mist in Settings to call.")
        }
        // SpeechAnalyzer runs on device; asking keeps older systems that gate it on this happy.
        _ = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard SpeechTranscriber.isAvailable else { return end("On-device speech recognition isn't available here.") }

        let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) ?? Locale(identifier: "en-US")
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        do {
            try? await AssetInventory.reserve(locale: locale)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                phase = .preparing("Downloading speech model…")
                try await request.downloadAndInstall()
            }
        } catch {
            return end("Couldn't get the speech model: \(error.localizedDescription)")
        }
        guard case .preparing = phase else { return }
        synthVoice = CallSynth.bestVoice(for: locale)

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            return end("Speech recognition has no usable audio format.")
        }
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            return end("Couldn't start listening: \(error.localizedDescription)")
        }
        guard case .preparing = phase else { await analyzer.cancelAndFinishNow(); return }
        self.analyzer = analyzer
        self.input = input
        resultsTask = Task { [weak self] in
            do {
                for try await r in transcriber.results { self?.handle(r) }
            } catch {
                self?.end("Listening stopped: \(error.localizedDescription)")
            }
        }

        VoiceNotePlayer.shared.stop()
        PreviewPlayer.shared.stop()
        BackgroundKeepAlive.shared.callStarted()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .allowBluetoothA2DP])
            try session.setActive(true)
            speakerOn = !Self.hasExternalOutput
            applySpeaker()
            audio.onRestart = { [weak self] in self?.stopSpeaking() }
            try audio.start(analyzerFormat: format, input: input)
        } catch {
            return end("Couldn't start the microphone: \(error.localizedDescription)")
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                if raw == AVAudioSession.InterruptionType.began.rawValue { self?.end("Call ended by an interruption.") }
            }
        }
        UIApplication.shared.isIdleTimerDisabled = true
        phase = chat.isRunning ? .thinking : .listening
        startTicking()
    }

    /// Hangs up and gives the audio session back. `reason` is shown when it wasn't the user.
    func end(_ reason: String? = nil) {
        if case .ended = phase { return }
        phase = .ended(reason)
        tickTask?.cancel()
        resultsTask?.cancel()
        stopSpeaking()
        input?.finish()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        audio.stop()
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        UIApplication.shared.isIdleTimerDisabled = false
        BackgroundKeepAlive.shared.callEnded()
        level = 0
    }

    // MARK: Controls

    func toggleMute() {
        isMuted.toggle()
        audio.meter.muted = isMuted
        finalText = ""
        volatileText = ""
        if phase == .listening { caption = "" }
    }

    func toggleSpeaker() {
        speakerOn.toggle()
        applySpeaker()
    }

    func toggleVoice() {
        voice = voice == .device ? .gateway : .device
        voice.save(for: characterID)
        notice = nil
    }

    /// Sends a typed message as part of the call.
    func sendTyped(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        send(t)
    }

    private func applySpeaker() {
        #if !targetEnvironment(macCatalyst)
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(speakerOn ? .speaker : .none)
        #endif
    }

    private static var hasExternalOutput: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .airPlay, .carAudio, .usbAudio].contains($0.portType)
        }
    }

    // MARK: Listening

    private var transcript: String {
        (finalText + volatileText).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func handle(_ r: SpeechTranscriber.Result) {
        guard isActive, !isMuted else { return }
        let start = r.range.start.seconds
        if start.isFinite, start < cutoff - 0.05 { return }
        let before = transcript
        let text = String(r.text.characters)
        if r.isFinal {
            finalText += text
            volatileText = ""
        } else {
            volatileText = text
        }
        let now = transcript
        guard now != before else { return }
        lastTextChange = .now
        // Barge-in: the user talking over the character stops it.
        if phase == .speaking, now.count >= 2 { bargeIn() }
        if phase != .speaking { caption = now }
    }

    private func bargeIn() {
        if let run = chat.runId { silenced.insert(run) }
        if let run = currentRun { silenced.insert(run) }
        stopSpeaking()
        phase = .listening
        caption = transcript
    }

    private func startTicking() {
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, self.isActive else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        let mic = audio.meter.mic, out = audio.meter.out
        let target = phase == .speaking ? out : mic
        level += (target - level) * (target > level ? 0.5 : 0.2)
        if mic > 0.35 { lastLoud = .now }
        guard !isMuted, !transcript.isEmpty, phase != .speaking else { return }
        let quietFor = ContinuousClock.now - lastTextChange
        // Wait for the words to settle and the room to go quiet; steady noise can't hold a turn open forever.
        if quietFor >= Self.endOfTurn, ContinuousClock.now - lastLoud >= .milliseconds(800) || quietFor >= .milliseconds(2500) {
            commitTurn()
        }
    }

    private func commitTurn() {
        let text = transcript
        cutoff = audio.meter.fedSeconds
        finalText = ""
        volatileText = ""
        send(text)
    }

    private func send(_ text: String) {
        stopSpeaking()
        awaitingReply = true
        sentAt = .now
        caption = text
        phase = .thinking
        sending = true
        Task {
            await chat.send("\(Self.tag) \(text)", attachments: [])
            sending = false
            if let run = chat.runId { seenRuns.insert(run) }
            if chat.optimisticUser == nil, chat.runId == nil, chat.lastError != nil {
                awaitingReply = false
                if phase == .thinking { phase = .listening }
                notice = chat.lastError
            }
            sync()
        }
    }

    // MARK: Replies

    /// Speaks reply bubbles that arrived since the last call. Run on every chat change.
    func sync() {
        guard isActive else { return }
        if let run = chat.runId {
            seenRuns.insert(run)
            if awaitingReply { speak(Self.speakable(chat.liveBubbles), run: run) }
        }
        guard !chat.isRunning, awaitingReply, !sending else { return }
        for m in chat.messages.suffix(4) where m.role == .assistant {
            let key = m.runId ?? m.id
            guard !finished.contains(key) else { continue }
            let ours = m.runId.map(seenRuns.contains) ?? false
            guard ours || (m.timestamp ?? .distantPast) >= sentAt.addingTimeInterval(-2) else { continue }
            finished.insert(key)
            speak(Self.speakable(Self.segments(of: m)), run: key)
        }
        awaitingReply = false
        if phase == .thinking, queue.isEmpty, playTask == nil { phase = .listening }
    }

    private var currentRun: String?

    private func speak(_ lines: [String], run: String) {
        guard !silenced.contains(run) else { return }
        let done = spoken[run] ?? 0
        guard lines.count > done else { return }
        spoken[run] = lines.count
        for line in lines[done...] {
            let text = SpokenText.clean(line)
            guard !text.isEmpty else { continue }
            currentRun = run
            queue.append((text, render(text)))
        }
        pump()
    }

    private func render(_ text: String) -> Task<AVAudioPCMBuffer?, Never> {
        let voice = voice, synthVoice = synthVoice, connection = chat.connection
        return Task { [weak self] in
            if voice == .gateway {
                do {
                    if let b = try await CallSynth.gateway(text, connection: connection) { return b }
                } catch {
                    self?.notice = "Gateway voice failed, using the on-device voice. \(error.localizedDescription)"
                }
            }
            return await CallSynth.onDevice(text, voice: synthVoice)
        }
    }

    private func pump() {
        guard playTask == nil, !queue.isEmpty else { return }
        playGeneration += 1
        let generation = playGeneration
        playTask = Task { [weak self] in
            while let self, !Task.isCancelled, !self.queue.isEmpty {
                let item = self.queue.removeFirst()
                guard let buffer = await item.audio.value, !Task.isCancelled, self.isActive else { continue }
                self.phase = .speaking
                self.caption = item.text
                await self.audio.play(buffer)
            }
            guard let self, self.playGeneration == generation else { return }
            self.playTask = nil
            if self.phase == .speaking {
                self.phase = self.awaitingReply || self.chat.isRunning ? .thinking : .listening
                if self.phase == .listening { self.caption = "" }
            }
        }
    }

    private func stopSpeaking() {
        for item in queue { item.audio.cancel() }
        queue = []
        playGeneration += 1
        playTask?.cancel()
        playTask = nil
        audio.stopPlayback()
    }

    // MARK: Segments

    private static func segments(of message: ChatMessage) -> [ReplySegment] {
        message.parts.enumerated().flatMap { i, part -> [ReplySegment] in
            switch part {
            case .text(_, let t):
                return ReplySegmenter.split(MessageText.cleanAssistant(t).0, baseID: "call-\(i)")
            case .audio(let id, let url, _, let transcript):
                return [.voice(id: id, VoiceNotePayload(text: transcript, gatewayPath: url))]
            default:
                return []
            }
        }
    }

    private static func speakable(_ segments: [ReplySegment]) -> [String] {
        segments.compactMap { seg in
            switch seg {
            case .text(_, let t): t
            case .voice(_, let p): p.text
            default: nil
            }
        }
    }
}
