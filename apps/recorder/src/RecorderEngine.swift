import AVFoundation
import UIKit

struct RecordingItem {
    let url: URL
    let name: String
    let created: Date
    let size: Int64
    let isClean: Bool
}

struct InputInfo {
    let uid: String
    let name: String
    let portType: AVAudioSession.Port
    let isExternal: Bool
}

/// Direct Form II transposed biquad used for the voice-band filters.
struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0
    var a1: Float = 0, a2: Float = 0
    var z1: Float = 0, z2: Float = 0

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    static func highPass(fc: Float, q: Float, sr: Float) -> Biquad {
        let w0 = 2 * Float.pi * fc / sr
        let cosw = cosf(w0)
        let alpha = sinf(w0) / (2 * q)
        let a0 = 1 + alpha
        var b = Biquad()
        b.b0 = ((1 + cosw) / 2) / a0
        b.b1 = -(1 + cosw) / a0
        b.b2 = ((1 + cosw) / 2) / a0
        b.a1 = (-2 * cosw) / a0
        b.a2 = (1 - alpha) / a0
        return b
    }

    static func peaking(fc: Float, q: Float, gainDB: Float, sr: Float) -> Biquad {
        let A = powf(10, gainDB / 40)
        let w0 = 2 * Float.pi * fc / sr
        let cosw = cosf(w0)
        let alpha = sinf(w0) / (2 * q)
        let a0 = 1 + alpha / A
        var b = Biquad()
        b.b0 = (1 + alpha * A) / a0
        b.b1 = (-2 * cosw) / a0
        b.b2 = (1 - alpha * A) / a0
        b.a1 = (-2 * cosw) / a0
        b.a2 = (1 - alpha / A) / a0
        return b
    }
}

/// Standalone Vincham recorder engine: AVAudioEngine input tap + software DSP
/// (120 Hz HPF → noise gate → upward AGC → soft limiter) → 16-bit WAV.
/// Supports headphones-aware monitoring, external microphone selection, background audio,
/// and offline Wiener enhancement (VinchamEnhancer).
final class RecorderEngine: NSObject, AVAudioPlayerDelegate {
    static let shared = RecorderEngine()

    enum Mode: String { case monitor, recordOnly = "record_only" }

    // Settings (written by UI)
    var mode: Mode = .monitor
    var gainDb: Double = 18.0
    var gateDb: Double = -62.0
    var monitorVolume: Float = 1.0
    var autoExternalMic: Bool = true
    var preferredInputUID: String?
    var voiceSensitivity: Double = 1.0
    var voiceActivated: Bool = false
    var liveTranscribe: Bool = false

    var onMeter: ((CGFloat, Double, Double) -> Void)?
    /// 16 log-spaced spectrum bands, 0...1. Delivered on the main queue.
    var onBands: (([CGFloat]) -> Void)?
    var onStateChange: (() -> Void)?

    private(set) var isRecording = false
    private(set) var isPaused = false
    private var pausedAccum: Double = 0
    private(set) var currentRecordURL: URL?
    private(set) var playingURL: URL?
    private(set) var currentMarks: [Double] = []
    private(set) var recordedDuration: Double = 0
    /// When the current (or last) recording started; used by the MCP layer.
    private(set) var startedAt: Date?
    /// Latest peak in dBFS and normalised level, refreshed by the meter tick.
    private(set) var lastPeakDb: Double = -120
    private(set) var lastLevel: CGFloat = 0
    /// Latest 16 spectrum bands, low to high frequency.
    private var lastBands: [CGFloat] = Array(repeating: 0, count: SpectrumView.bandCount)

    private let engineLock = NSLock()
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var stereoFormat: AVAudioFormat?
    private var audioFile: AVAudioFile?
    private var startDate: Date?
    private var lastMeterTime: CFAbsoluteTime = 0

    // DSP state (tap thread only)
    private var hpPrevInput: Float = 0
    private var hpPrevOutput: Float = 0
    private var agcGain: Float = 1.0
    private var hpAlpha: Float = 0.9845
    private var hpFilter = Biquad()
    private var presenceFilter = Biquad()
    private var noiseFloorRms: Float = 0.0005
    private let spectrum = SpectrumView()
    /// Rolling window of recent audio for the MCP chunk endpoint.
    private let chunkBuffer = AudioChunkBuffer()
    private var vadHold: Double = 0
    private var vadWriting: Bool = false
    private var preRoll: [[Float]] = []

    private var audioPlayer: AVAudioPlayer?

    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    // MARK: - Permissions

    var micPermission: AVAudioApplication.recordPermission {
        AVAudioApplication.shared.recordPermission
    }

    func requestMicPermission(_ completion: @escaping (Bool) -> Void) {
        if micPermission == .granted { completion(true); return }
        AVAudioApplication.requestRecordPermission { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    // MARK: - External microphones

    static func isExternalPort(_ t: AVAudioSession.Port) -> Bool {
        switch t {
        case .usbAudio, .lineIn, .headsetMic, .bluetoothHFP, .bluetoothLE, .airPlay, .carAudio:
            return true
        default:
            return false
        }
    }

    func activateSessionForListing() {
        let s = AVAudioSession.sharedInstance()
        if !isRecording { try? s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP]) }
        try? s.setActive(true)
    }

    func availableInputs() -> [InputInfo] {
        let list = AVAudioSession.sharedInstance().availableInputs ?? []
        return list.map { d in
            InputInfo(uid: d.uid, name: d.portName, portType: d.portType, isExternal: RecorderEngine.isExternalPort(d.portType))
        }
    }

    func currentInputName() -> String {
        let ins = AVAudioSession.sharedInstance().currentRoute.inputs
        return ins.map { $0.portName }.joined(separator: " + ")
    }

    func currentOutputName() -> String {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs
        return outs.map { $0.portName }.joined(separator: " + ")
    }

    private func chooseInput(session: AVAudioSession) -> AVAudioSessionPortDescription? {
        let inputs = session.availableInputs ?? []
        if let uid = preferredInputUID, let m = inputs.first(where: { $0.uid == uid }) {
            return m
        }
        if autoExternalMic {
            for t in [AVAudioSession.Port.usbAudio, .lineIn] {
                if let m = inputs.first(where: { $0.portType == t }) { return m }
            }
        }
        return inputs.first(where: { $0.portType == .builtInMic }) ?? inputs.first
    }

    private func headphoneOutputs(_ session: AVAudioSession) -> Bool {
        session.currentRoute.outputs.contains { o in
            switch o.portType {
            case .headphones, .bluetoothHFP, .bluetoothA2DP, .bluetoothLE, .usbAudio:
                return true
            default:
                return false
            }
        }
    }

    // MARK: - Recording

    func start(completion: @escaping (String?) -> Void) {
        if isRecording { completion(nil); return }
        if micPermission != .granted {
            AVAudioApplication.requestRecordPermission { granted in
                DispatchQueue.main.async {
                    if granted {
                        self.start(completion: completion)
                    } else {
                        completion(L10n.t("麦克风权限未开启，请到系统设置中允许 Vincham 使用麦克风。"))
                    }
                }
            }
            return
        }

        // The keep-alive holds a .playback session; recording needs
        // .playAndRecord. Release it first or setCategory fails with !cat (560557684).
        // iOS refuses to configure a record-capable session from the
        // background, so surface that plainly instead of an OSStatus number.
        if UIApplication.shared.applicationState != .active {
            completion(L10n.t("App 在后台，无法开始新的录音。请先在手机上打开 Vincham，或让 App 保持在前台。"))
            return
        }

        // The keep-alive already holds .playAndRecord, the same category the
        // recorder needs. Stop its silent player but keep the session active:
        // re-configuring an active session's category is what iOS refuses with
        // !cat (560557684), so the only thing left to do here is start using it.
        let keepAliveWasActive = BackgroundKeeper.shared.isActive
        if keepAliveWasActive { BackgroundKeeper.shared.stopForRecording() }
        // The session may already be sitting in .playAndRecord courtesy of the
        // keep-alive. Re-applying the category to an active session is exactly
        // what iOS rejects with !cat (560557684), so only configure it when
        // nobody has yet.
        let sessionReady = BackgroundKeeper.shared.sessionConfigured

        let session = AVAudioSession.sharedInstance()
        var step = "session.setCategory"
        do {
            if !sessionReady {
                // Nothing has configured the session yet, so do it from scratch.
                try session.setActive(false, options: [.notifyOthersOnDeactivation])
            }
            if mode == .monitor {
                if !sessionReady {
                    try session.setCategory(.playAndRecord, mode: .default,
                                            options: [.defaultToSpeaker, .allowBluetoothHFP])
                }
            } else {
                // .measurement is the ideal mode for quiet sources (OS AGC and
                // the speech gate off), but some iOS builds reject it outright
                // with !cat. Start there and fall back to .default so recording
                // still works, noting which one took effect.
                if !sessionReady {
                    do {
                        try session.setCategory(.playAndRecord, mode: .measurement, options: [])
                    } catch {
                        try session.setCategory(.playAndRecord, mode: .default,
                                                options: [.defaultToSpeaker])
                    }
                }
            }

            step = "session.setActive"
            try session.setActive(true)

            step = "session.setPreferredInput"
            if let input = chooseInput(session: session) {
                try? session.setPreferredInput(input)
            }

            step = "session.route"
            if mode == .monitor && !headphoneOutputs(session) {
                try session.overrideOutputAudioPort(.speaker)
            }

            step = "engine.setup"
            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            var hw = inputNode.outputFormat(forBus: 0)
            if hw.sampleRate <= 0 || hw.channelCount == 0 {
                let rate = session.sampleRate > 0 ? session.sampleRate : 48000.0
                hw = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            }
            let sr = hw.sampleRate

            let player = AVAudioPlayerNode()
            let stereo = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: stereo)

            step = "audioFile.create"
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyyMMdd_HHmmss"
            let url = RecorderEngine.documentsURL.appendingPathComponent("Vincham_\(fmt.string(from: Date())).wav")
            let wavSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sr,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let file = try AVAudioFile(
                forWriting: url,
                settings: wavSettings,
                commonFormat: .pcmFormatInt16,
                interleaved: false
            )

            let hpBQ = Biquad.highPass(fc: 140, q: 0.707, sr: Float(sr))
            let presDB = Float(voiceSensitivity) * 6.0
            let presBQ = Biquad.peaking(fc: 2400, q: 0.9, gainDB: presDB, sr: Float(sr))

            engineLock.lock()
            self.engine = engine
            self.playerNode = player
            self.stereoFormat = stereo
            self.audioFile = file
            self.currentRecordURL = url
            self.agcGain = powf(10.0, Float(gainDb / 20.0))
            self.hpFilter = hpBQ
            self.presenceFilter = presBQ
            self.noiseFloorRms = 0.0005
            self.spectrum.reset()
            self.chunkBuffer.begin(sampleRate: sr)
            self.vadHold = 0
            self.vadWriting = false
            self.preRoll = []
            self.isRecording = true
            self.startDate = Date()
            self.startedAt = self.startDate
            engineLock.unlock()

            step = "input.installTap"
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: hw) { [weak self] buffer, _ in
                self?.processTap(buffer, file: file)
            }

            engine.mainMixerNode.outputVolume = mode == .monitor ? monitorVolume : 0.0
            if liveTranscribe {
                LiveTranscriber.shared.onUpdate = { [weak self] _ in self?.onStateChange?() }
                _ = LiveTranscriber.shared.start()
            }
            step = "engine.start"
            try engine.start()
            if mode == .monitor { player.play() }
            installInterruptionObserver()
            onStateChange?()
            completion(nil)
        } catch {
            cleanupAfterFailedStart()
            if keepAliveWasActive { _ = BackgroundKeeper.shared.start() }
            let ns = error as NSError
            completion(L10n.f("无法启动录音（%@）：%@ [%@ %ld]", step, error.localizedDescription, ns.domain, ns.code))
        }
    }

    /// Freezes capture in place: nothing is written and the mic stays open, so
    /// resuming picks up with no session restart (no audible glitch or clip).
    @discardableResult
    func pause() -> Bool {
        guard isRecording, !isPaused else { return false }
        isPaused = true
        pausedAccum += Date().timeIntervalSince(startDate ?? Date())
        onStateChange?()
        return true
    }

    @discardableResult
    func resume() -> Bool {
        guard isRecording, isPaused else { return false }
        isPaused = false
        startDate = Date()
        onStateChange?()
        return true
    }

    private func cleanupAfterFailedStart() {
        engineLock.lock()
        let e = engine
        engine = nil
        playerNode = nil
        stereoFormat = nil
        audioFile = nil
        isRecording = false
        engineLock.unlock()
        e?.inputNode.removeTap(onBus: 0)
        e?.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        BackgroundKeeper.shared.invalidateSession()
        removeInterruptionObserver()
    }

    @discardableResult
    func stop() -> URL? {
        guard isRecording else { return nil }
        engineLock.lock()
        let e = engine
        let p = playerNode
        let url = currentRecordURL
        engine = nil
        playerNode = nil
        stereoFormat = nil
        audioFile = nil
        isRecording = false
        engineLock.unlock()
        p?.stop()
        if let e = e {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
        }
        let text = LiveTranscriber.shared.isRunning ? LiveTranscriber.shared.stop() : ""
        removeInterruptionObserver()

        // Hand the session straight to the keep-alive when it is enabled: a
        // deactivate/reactivate round trip in between is an extra chance to be
        // refused, and the category is already the one the keeper wants.
        if Prefs.keepAlive {
            _ = BackgroundKeeper.shared.start()
        } else {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }

        if let url = url {
            var meta = RecordingMeta.load(for: url)
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                meta.transcript = meta.transcript.isEmpty ? text : meta.transcript + "\n" + text
            }
            meta.marks = currentMarks
            meta.save(for: url)
            if let f = try? AVAudioFile(forReading: url) {
                recordedDuration = Double(f.length) / f.processingFormat.sampleRate
            }
        }
        currentMarks = []
        chunkBuffer.clear()
        onStateChange?()
        return url
    }

    private func processTap(_ buffer: AVAudioPCMBuffer, file: AVAudioFile) {
        if isPaused { return }
        guard let cd = buffer.floatChannelData else { return }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return }

        engineLock.lock()
        let isMonitor = (mode == .monitor)
        let player = playerNode
        let stereo = stereoFormat
        let targetGainLinear = powf(10.0, Float(gainDb / 20.0))
        let gateLinear = powf(10.0, Float(gateDb / 20.0))
        let started = startDate ?? Date()
        engineLock.unlock()

        var smoothed = agcGain
        var hpF = hpFilter
        var presF = presenceFilter
        var floorRms = noiseFloorRms

        let ch = Int(buffer.format.channelCount)
        let s0 = cd[0]
        let s1 = ch > 1 ? cd[1] : cd[0]

        guard let monoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: AVAudioFrameCount(n)) else { return }
        mono.frameLength = AVAudioFrameCount(n)
        let out = mono.floatChannelData![0]

        // Pass 1: voice-band filters (2nd-order HPF 140 Hz + 2.4 kHz presence peak) and band energy.
        var peak: Float = 0
        var bandSumSq: Double = 0
        for i in 0..<n {
            let raw: Float = ch > 1 ? (s0[i] + s1[i]) * 0.5 : s0[i]
            let f = presF.process(hpF.process(raw))
            out[i] = f
            let a = abs(f)
            if a > peak { peak = a }
            bandSumSq += Double(f * f)
        }
        let bandRms = sqrtf(Float(bandSumSq / Double(n)))

        // Adaptive noise-floor tracking + voice activity detection (VAD).
        let isSpeech = bandRms > max(floorRms * 1.8, gateLinear)
        if bandRms < floorRms {
            floorRms += (bandRms - floorRms) * 0.10
        } else if isSpeech {
            floorRms += (bandRms - floorRms) * 0.0002
        } else {
            floorRms += (bandRms - floorRms) * 0.01
        }
        if floorRms < 1e-6 { floorRms = 1e-6 }

        // Speech activity boosts the target level (up to +35% × sensitivity) and deepens
        // the gate for non-speech frames, making weak voice stand out of the noise floor.
        let sens = Float(voiceSensitivity)
        let speechBoost: Float = isSpeech ? (1.0 + 0.35 * sens) : 1.0
        let targetLevel: Float = 0.125 * speechBoost
        let gateFactor: Float = isSpeech ? 1.0 : 0.08

        // Pass 2: upward AGC + soft limiter.
        var sumSq: Double = 0
        for i in 0..<n {
            let a = abs(out[i])
            let rawGain = a > 1e-6 ? (targetLevel / a) : targetGainLinear
            let desired = min(max(rawGain, targetGainLinear * 0.35), targetGainLinear * 3.0) * gateFactor
            let coeff: Float = desired < smoothed ? 0.35 : 0.002
            smoothed += (desired - smoothed) * coeff
            var s = out[i] * smoothed
            let av = abs(s)
            if av > 0.75 {
                let ex = av - 0.75
                s = (s > 0 ? 1 : -1) * (0.75 + ex / (1.0 + ex * 6.0))
            }
            s = max(min(s, 0.98), -0.98)
            out[i] = s
            sumSq += Double(s * s)
        }
        hpFilter = hpF
        presenceFilter = presF
        noiseFloorRms = floorRms
        agcGain = smoothed

        // Write processed mono PCM16 WAV.
        // Voice-activated recording: write only while speech is present
        // (with ~0.25 s pre-roll and ~0.6 s tail). Quiet periods stay silent.
        var writeNow = true
        if voiceActivated {
            let dt = Double(n) / Double(buffer.format.sampleRate)
            if isSpeech {
                if !vadWriting {
                    vadWriting = true
                    for b in preRoll { writePCM(b, file: file) }
                    preRoll.removeAll()
                }
                vadHold = 0.6
            } else if vadHold > 0 {
                vadHold -= dt
            } else {
                vadWriting = false
            }
            writeNow = vadWriting
            if !writeNow {
                preRoll.append(Array(UnsafeBufferPointer(start: out, count: n)))
                if preRoll.count > 12 { preRoll.removeFirst() }
            }
        }

        if writeNow {
            writePCM(Array(UnsafeBufferPointer(start: out, count: n)), file: file)
        }

        feedTranscriber(mono)

        // Mirror the same audio into the rolling window so a remote model can
        // pull recent seconds mid-recording.
        chunkBuffer.append(UnsafeBufferPointer(start: out, count: n))

        // Live monitor playback via speaker/headphones (silent while VAD-gated off).
        let monitorNow = !voiceActivated || writeNow
        if isMonitor, monitorNow, let player = player, let stereo = stereo,
           let sb = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: AVAudioFrameCount(n)) {
            sb.frameLength = AVAudioFrameCount(n)
            let l = sb.floatChannelData![0]
            let r = sb.floatChannelData![1]
            for i in 0..<n {
                l[i] = out[i]
                r[i] = out[i]
            }
            player.scheduleBuffer(sb, completionHandler: nil)
        }

        let now = CFAbsoluteTimeGetCurrent()
        if now - lastMeterTime > 0.08 {
            lastMeterTime = now
            let bands = spectrum.computeBands(from: UnsafePointer(out), count: n, sampleRate: Float(buffer.format.sampleRate))
            let rms = sqrt(sumSq / Double(n))
            let peakDb = peak > 1e-6 ? 20.0 * log10(Double(peak)) : -120.0
            let level = CGFloat(max(0.0, min(1.0, (peakDb + 60.0) / 60.0)))
            let elapsed = Date().timeIntervalSince(started)
            lastPeakDb = peakDb
            lastLevel = level
            lastBands = bands
            DispatchQueue.main.async { [weak self] in
                self?.onMeter?(level, elapsed, peakDb)
                self?.onBands?(bands)
            }
        }
    }

    /// Drops a bookmark at the current position (recording) and returns its time.
    @discardableResult
    func addMark() -> Double {
        guard isRecording, let started = startDate else { return 0 }
        let t = Date().timeIntervalSince(started)
        currentMarks.append(t)
        onStateChange?()
        return t
    }

    private func feedTranscriber(_ mono: AVAudioPCMBuffer) {
        guard liveTranscribe, LiveTranscriber.shared.isRunning else { return }
        // The recognizer copies the samples synchronously, so reuse is safe.
        guard let copy = AVAudioPCMBuffer(pcmFormat: mono.format, frameCapacity: mono.frameLength) else { return }
        copy.frameLength = mono.frameLength
        let src = mono.floatChannelData![0]
        let dst = copy.floatChannelData![0]
        for i in 0..<Int(mono.frameLength) { dst[i] = src[i] }
        LiveTranscriber.shared.append(copy)
    }

    private func writePCM(_ samples: [Float], file: AVAudioFile) {
        let cnt = samples.count
        guard cnt > 0,
              let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(cnt)) else { return }
        pcm.frameLength = AVAudioFrameCount(cnt)
        let dst = pcm.int16ChannelData![0]
        for i in 0..<cnt {
            dst[i] = Int16(max(-1.0, min(1.0, samples[i])) * 32767.0)
        }
        try? file.write(from: pcm)
    }

    // MARK: - Enhance

    func enhance(url: URL, noiseReductionDb: Double, targetLevelDb: Double, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let out = VinchamEnhancer.enhance(
                sourceURL: url,
                noiseReductionDB: noiseReductionDb,
                gainTargetDB: targetLevelDb
            )
            DispatchQueue.main.async { completion(out) }
        }
    }

    // MARK: - Library

    /// Most recent `seconds` of captured audio as a 16 kHz mono WAV, for the
    /// remote-control chunk endpoint. Nil when nothing has been captured.
    func recentAudioChunk(seconds: Double) -> (data: Data, seconds: Double)? {
        chunkBuffer.snapshot(seconds: seconds)
    }

    /// How much audio the rolling window currently holds.
    var chunkSecondsAvailable: Double { chunkBuffer.secondsAvailable }

    /// Snapshot of the current spectrum bands for the MCP layer.
    func currentBands() -> [CGFloat] { lastBands }

    func listRecordings() -> [RecordingItem] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: RecorderEngine.documentsURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var items: [RecordingItem] = []
        for u in urls where u.pathExtension.lowercased() == "wav" {
            let vals = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let name = u.lastPathComponent
            items.append(RecordingItem(
                url: u,
                name: name,
                created: vals?.contentModificationDate ?? Date.distantPast,
                size: Int64(vals?.fileSize ?? 0),
                isClean: name.hasSuffix("_clean.wav")
            ))
        }
        items.sort { $0.created > $1.created }
        return items
    }

    func delete(url: URL) {
        RecordingMeta.delete(for: url)
        try? FileManager.default.removeItem(at: url)
        let name = url.lastPathComponent
        if !name.hasSuffix("_clean.wav") {
            let clean = url.deletingLastPathComponent()
                .appendingPathComponent(url.deletingPathExtension().lastPathComponent + "_clean.wav")
            try? FileManager.default.removeItem(at: clean)
        }
    }

    // MARK: - Playback

    func play(url: URL) -> String? {
        do {
            stopPlayback()
            let s = AVAudioSession.sharedInstance()
            // Only configure if nothing holds the session yet. Re-applying the
            // category to an active session is refused with !cat (560557684) —
            // the same trap that broke starting a recording.
            if !BackgroundKeeper.shared.sessionConfigured {
                try s.setCategory(.playAndRecord, mode: .default,
                                  options: [.defaultToSpeaker, .allowBluetoothHFP])
            }
            if !headphoneOutputs(s) {
                try? s.overrideOutputAudioPort(.speaker)
            }
            try s.setActive(true)
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            let sp = Float(Prefs.playSpeed)
            p.enableRate = true
            if sp > 0.01 { p.rate = sp }
            p.play()
            audioPlayer = p
            playingURL = url
            onStateChange?()
            return nil
        } catch {
            return L10n.f("播放失败：%@", error.localizedDescription)
        }
    }

    /// Changes speed of the currently playing clip (1.0 = normal).
    func setRate(_ r: Float) {
        Prefs.playSpeed = Double(r)
        guard let p = audioPlayer else { return }
        p.enableRate = true
        p.rate = r
    }

    /// Exports a lightweight M4A (AAC 96 kbps) next to the WAV for sharing.
    /// Returns the new file URL, or nil with an error message.
    func exportM4A(_ src: URL, completion: @escaping (URL?, String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let dst = src.deletingPathExtension().appendingPathExtension("m4a")
            try? FileManager.default.removeItem(at: dst)
            guard let inFile = try? AVAudioFile(forReading: src) else {
                DispatchQueue.main.async { completion(nil, L10n.t("无法读取源文件")) }
                return
            }
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: min(inFile.processingFormat.sampleRate, 48000),
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96000,
            ]
            do {
                let out = try AVAudioFile(forWriting: dst, settings: settings,
                                          commonFormat: .pcmFormatFloat32, interleaved: false)
                let chunk: AVAudioFrameCount = 32768
                guard let buf = AVAudioPCMBuffer(pcmFormat: inFile.processingFormat, frameCapacity: chunk) else {
                    DispatchQueue.main.async { completion(nil, L10n.t("导出失败")) }
                    return
                }
                while inFile.framePosition < inFile.length {
                    try inFile.read(into: buf, frameCount: chunk)
                    if buf.frameLength == 0 { break }
                    try out.write(from: buf)
                }
                DispatchQueue.main.async { completion(dst, nil) }
            } catch {
                DispatchQueue.main.async { completion(nil, error.localizedDescription) }
            }
        }
    }

    func stopPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        playingURL = nil
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            self.audioPlayer = nil
            self.playingURL = nil
            self.onStateChange?()
        }
    }

    // MARK: - Interruptions

    private var interruptionObserver: NSObjectProtocol?

    private func installInterruptionObserver() {
        removeInterruptionObserver()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] n in
            guard let info = n.userInfo,
                  let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let t = AVAudioSession.InterruptionType(rawValue: raw),
                  t == .began else { return }
            _ = self?.stop()
        }
    }

    private func removeInterruptionObserver() {
        if let o = interruptionObserver {
            NotificationCenter.default.removeObserver(o)
            interruptionObserver = nil
        }
    }
}
