import AVFoundation
import Foundation

/// Keeps Mist running in the background by looping silent audio, so the gateway WebSocket
/// stays open and replies can be notified the moment they arrive. Sideloaded builds on a free
/// Apple ID can't use push notifications, so this is the only way to get instant alerts.
/// It mixes with other audio, so music and calls aren't interrupted.
@MainActor
final class BackgroundKeepAlive {
    static let shared = BackgroundKeepAlive()

    private var player: AVAudioPlayer?
    private var wanted = false
    /// A voice call owns the audio session until it hangs up.
    private var inCall = false
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, self.wanted, let raw else { return }
                switch AVAudioSession.InterruptionType(rawValue: raw) {
                case .began:
                    // Usually another app (Spotify) taking over while a Mist voice note held the
                    // audio. Pause the note and rejoin as mixable audio so Mist stays awake.
                    // During a phone call this fails, and the `.ended` below picks it up.
                    VoiceNotePlayer.shared.pauseForInterruption()
                    PreviewPlayer.shared.stop()
                    self.resume()
                case .ended:
                    self.resume()
                default:
                    break
                }
            }
        }
    }

    func start() {
        #if !targetEnvironment(macCatalyst)
        wanted = true
        resume()
        #endif
    }

    func stop() {
        wanted = false
        player?.stop()
        player = nil
    }

    /// A voice call is taking the audio session over (record and play).
    func callStarted() {
        inCall = true
        player?.stop()
    }

    /// The call hung up: go back to mixable silence, or let other apps' audio resume.
    func callEnded() {
        inCall = false
        if wanted {
            resume()
        } else {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// A voice note or preview finished or paused. Hand the audio session back to mixable
    /// silence, so starting Spotify afterwards doesn't stop Mist in the background.
    func mistAudioStopped() {
        guard wanted else { return }
        resume()
    }

    private func resume() {
        guard !inCall else { return }
        let session = AVAudioSession.sharedInstance()
        // A voice note that's still playing keeps its own session; switching it to mixable
        // mid-note would glitch it. Once it stops, `mistAudioStopped` switches over.
        if !VoiceNotePlayer.shared.isPlaying, PreviewPlayer.shared.playing == nil {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try? session.setActive(true)
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silence)
            player?.numberOfLoops = -1
            player?.volume = 0
        }
        player?.play()
    }

    /// One second of 8 kHz mono 16-bit silence as a WAV file.
    private static let silence: Data = {
        let sampleRate: UInt32 = 8000
        let samples = Int(sampleRate)
        let dataSize = UInt32(samples * 2)
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36) + dataSize)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(sampleRate); put(sampleRate * 2); put(UInt16(2)); put(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); put(dataSize)
        d.append(Data(count: Int(dataSize)))
        return d
    }()
}
