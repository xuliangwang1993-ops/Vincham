import AVFoundation

/// Keeps the process alive in the background so the MCP server stays reachable.
///
/// iOS suspends an app shortly after it leaves the foreground, which tears down
/// `NWListener` and makes remote control impossible. Declaring the `audio`
/// background mode is not enough on its own: the system only keeps the process
/// running while audio is actually flowing. So this class holds an audio session
/// open and plays silence through it.
///
/// Why silence and not the microphone: recording in the background would light
/// up the orange privacy indicator permanently and drain the battery harder. A
/// silent playback stream is enough to hold the audio background mode.
///
/// The output must be genuinely silent but not a zeroed buffer: a run of exactly
/// zero samples can be optimised away by the audio stack. Instead it plays a
/// stream of alternating ±1 LSB samples, which is inaudible (-90 dBFS) yet keeps
/// the render callback active.
final class BackgroundKeeper {

    static let shared = BackgroundKeeper()

    private var player: AVAudioPlayer?
    private var silenceURL: URL?
    private(set) var isActive = false
    /// True once we have put the session into .playAndRecord. Recorders and the
    /// keeper share that configuration; re-applying it on an active session is
    /// what iOS rejects with !cat, so it must be done at most once.
    private(set) var sessionConfigured = false
    /// Why the last start() failed, for the diagnostics tool.
    private(set) var lastError: String?

    private init() {}

    /// Starts holding the process open. Safe to call repeatedly.
    @discardableResult
    func start() -> String? {
        if isActive { return nil }
        do {
            let session = AVAudioSession.sharedInstance()
            // Use .playAndRecord, not .playback: the recorder also needs this
            // category, and switching categories on an active session is refused
            // by iOS with !cat (560557684). Holding the same category from the
            // start means starting a recording only has to install a tap.
            // .mixWithOthers is included because a non-mixing record session is
            // refused when other audio is already playing — and the samples are
            // inaudible, so there is nothing to mix for anyway.
            let needsConfig = !sessionConfigured
            if needsConfig {
                try session.setCategory(.playAndRecord, mode: .default,
                                        options: [.defaultToSpeaker, .mixWithOthers, .allowBluetoothHFP])
            }
            try session.setActive(true)

            let url = try makeSilenceFile()
            let p = try AVAudioPlayer(contentsOf: url)
            p.numberOfLoops = -1          // loop forever
            // Do NOT set volume = 0: the system then sees a silent output and
            // treats the app as idle, suspending it (requests stop being served
            // while the port still accepts connections). The samples themselves
            // are +-1 LSB, i.e. -90 dBFS, which is inaudible anyway.
            p.volume = 1.0
            p.prepareToPlay()
            guard p.play() else {
                return L10n.t("无法进入待命模式")
            }
            player = p
            silenceURL = url
            isActive = true
            // Only now is the session genuinely in the category we expect.
            if needsConfig { sessionConfigured = true }
            lastError = nil
            return nil
        } catch {
            lastError = error.localizedDescription
            return error.localizedDescription
        }
    }

    /// Retries start() a few times with a short backoff. Activation can fail
    /// transiently right after launch while the system settles other sessions.
    func startWithRetry(attempts: Int = 3) {
        guard !isActive else { return }
        if start() == nil { return }
        guard attempts > 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.startWithRetry(attempts: attempts - 1)
        }
    }

    /// Forgets that the session was configured. Call after deactivating it, so
    /// the next start() re-applies the category instead of assuming it survived.
    func invalidateSession() {
        sessionConfigured = false
    }

    /// Stops the silent loop but leaves the audio session active and in
    /// .playAndRecord, so the recorder can take it over without touching the
    /// category. Restart the loop with start() once recording ends.
    func stopForRecording() {
        player?.stop()
        player = nil
        isActive = false
        // sessionConfigured stays true: the recorder keeps using .playAndRecord.
        // Keep the silence file: start() reuses it and re-creating it would
        // cost a file write on the audio-critical path.
    }

    /// Stops the silent loop. Deactivates the session only when asked: the
    /// recorder calls this right before configuring its own session, and
    /// deactivating would make that configuration fail.
    func stop(deactivateSession: Bool = false) {
        player?.stop()
        player = nil
        isActive = false
        if let u = silenceURL {
            try? FileManager.default.removeItem(at: u)
            silenceURL = nil
        }
        if deactivateSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            sessionConfigured = false
        }
    }

    /// Writes a short loopable WAV of ±1 LSB dither into the caches directory.
    private func makeSilenceFile() throws -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = dir.appendingPathComponent("vincham-keepalive.wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }

        let sampleRate = 44100.0
        // Ten seconds rather than one: fewer loop restarts means fewer moments
        // where the system could consider the stream idle.
        let seconds = 10.0
        let frames = AVAudioFrameCount(sampleRate * seconds)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: .pcmFormatInt16, interleaved: false)
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                         frameCapacity: frames) else {
            throw NSError(domain: "vincham.keepalive", code: -1)
        }
        buf.frameLength = frames
        if let ch = buf.int16ChannelData {
            let data = ch[0]
            for i in 0..<Int(frames) {
                data[i] = (i % 2 == 0) ? 1 : -1
            }
        }
        try file.write(from: buf)
        return url
    }
}
