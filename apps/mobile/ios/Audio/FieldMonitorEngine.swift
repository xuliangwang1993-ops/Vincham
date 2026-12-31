import AVFoundation
import Foundation

/// Headphone-free field monitor and high-gain recorder for Vincham Setting.
///
/// Uses the simplest, most compatible AVAudioEngine topology (no AU effect nodes):
///   inputNode tap (hardware format) -> software DSP (rumble HPF + noise gate + AGC + soft limiter)
///     -> mono PCM16 WAV on disk
///     -> AVAudioPlayerNode (stereo scheduleBuffer -> mainMixerNode -> speaker, via defaultToSpeaker)
///
/// Works without headphones and avoids AU graph format-negotiation errors (-10868).
enum FieldMonitorError: Error {
  case startFailed(String)
  case enhanceFailed(String)
}

final class FieldMonitorEngine {
  static let shared = FieldMonitorEngine()

  enum Mode: String {
    case monitor
    case recordOnly = "record_only"
  }

  private let lock = NSLock()
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var stereoFormat: AVAudioFormat?
  private var audioFile: AVAudioFile?
  private var recordURL: URL?
  private var activeMode: Mode = .monitor
  private var gainDB: Double = 18.0
  private var noiseGateDB: Double = -62.0
  private var monitorVolume: Float = 1.0

  private var peakLevelDB: Double = -120.0
  private var rmsLevelDB: Double = -120.0
  private var appliedGainDB: Double = 0.0
  private var startedAt: Date?
  private var lastMeterEmit = CFAbsoluteTimeGetCurrent()
  private var interruptionObserver: NSObjectProtocol?

  // DSP state — touched only inside the tap callback thread.
  private var hpPrevInput: Float = 0
  private var hpPrevOutput: Float = 0
  private var agcGain: Float = 1.0
  private var hpAlpha: Float = 0.9845

  var onMeterEvent: (([String: Any]) -> Void)?

  private init() {}

  func currentStatus() -> [String: Any] {
    lock.lock()
    defer { lock.unlock() }
    return snapshotLocked()
  }

  private func snapshotLocked() -> [String: Any] {
    let elapsed = startedAt.map { max(0.0, Date().timeIntervalSince($0)) } ?? 0.0
    return [
      "running": engine != nil,
      "mode": activeMode.rawValue,
      "gainDb": gainDB,
      "noiseGateDb": noiseGateDB,
      "peakDb": peakLevelDB,
      "rmsDb": rmsLevelDB,
      "appliedGainDb": appliedGainDB,
      "elapsedSeconds": elapsed,
      "outputPath": recordURL?.path ?? "",
    ]
  }

  func updateSettings(gainDb: Double?, noiseGateDb: Double?, monitorGain: Double?) {
    lock.lock()
    defer { lock.unlock() }
    if let gainDb = gainDb { gainDB = min(max(gainDb, 0.0), 42.0) }
    if let noiseGateDb = noiseGateDb { noiseGateDB = min(max(noiseGateDb, -80.0), -20.0) }
    if let monitorGain = monitorGain {
      monitorVolume = Float(min(max(monitorGain, 0.0), 2.0))
      engine?.mainMixerNode.outputVolume = activeMode == .monitor ? monitorVolume : 0.0
    }
  }

  func start(
    mode: String,
    gainDb: Double,
    noiseGateDb: Double,
    monitorGain: Double,
    completion: @escaping (Result<[String: Any], FieldMonitorError>) -> Void
  ) {
    lock.lock()
    if engine != nil {
      // Already running: just update settings.
      lock.unlock()
      updateSettings(gainDb: gainDb, noiseGateDb: noiseGateDb, monitorGain: monitorGain)
      completion(.success(currentStatus()))
      return
    }
    lock.unlock()

    let chosenMode = Mode(rawValue: mode) ?? .monitor
    let session = AVAudioSession.sharedInstance()
    session.requestRecordPermission { [weak self] granted in
      guard let self = self else { return }
      guard granted else {
        DispatchQueue.main.async {
          completion(.failure(.startFailed("麦克风权限未开启，请到系统设置中允许 SoundTitle 使用麦克风。")))
        }
        return
      }

      var step = "session.setCategory"
      do {
        if chosenMode == .monitor {
          try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.defaultToSpeaker, .allowBluetoothHFP]
          )
        } else {
          // Measurement mode disables OS AGC / speech gate: best sensitivity for quiet sounds.
          try session.setCategory(.playAndRecord, mode: .measurement, options: [.allowBluetoothHFP])
        }

        step = "session.setActive"
        try session.setActive(true)

        // Route-aware output: with headphones connected, listen through them (no speaker→mic
        // feedback loop); without headphones, force the built-in speaker (headphone-free mode).
        // Either way, prefer the phone's built-in mic for pickup (not the headset mic).
        step = "session.route"
        let hasHeadphones = session.currentRoute.outputs.contains { out in
          switch out.portType {
          case .headphones, .bluetoothHFP, .bluetoothA2DP, .bluetoothLE, .usbAudio:
            return true
          default:
            return false
          }
        }
        if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
          try? session.setPreferredInput(builtIn)
        }
        if chosenMode == .monitor && !hasHeadphones {
          step = "session.overrideOutputAudioPort"
          try session.overrideOutputAudioPort(.speaker)
        }

        step = "engine.setup"
        let engine = AVAudioEngine()
        let input = engine.inputNode
        var hwFormat = input.outputFormat(forBus: 0)
        if hwFormat.sampleRate <= 0 || hwFormat.channelCount == 0 {
          let rate = session.sampleRate > 0 ? session.sampleRate : 48000.0
          guard let fallback = AVAudioFormat(
            standardFormatWithSampleRate: rate,
            channels: 1
          ) else {
            throw NSError(domain: "FieldMonitor", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法建立输入音频格式"])
          }
          hwFormat = fallback
        }
        let sr = hwFormat.sampleRate

        // Player node for live speaker monitoring (monitor mode only).
        let player = AVAudioPlayerNode()
        let stereo = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: stereo)

        step = "audioFile.create"
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
          .appendingPathComponent("field-recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date())
          .replacingOccurrences(of: ":", with: "-")
        let url = dir.appendingPathComponent("monitor_\(stamp).wav")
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

        // DSP coefficients for this sample rate (~120 Hz one-pole high-pass).
        let rc = 1.0 / (2.0 * Double.pi * 120.0)
        let dt = 1.0 / sr
        let alpha = Float(rc / (rc + dt))

        lock.lock()
        activeMode = chosenMode
        self.gainDB = min(max(gainDb, 0.0), 42.0)
        self.noiseGateDB = min(max(noiseGateDb, -80.0), -20.0)
        self.monitorVolume = Float(min(max(monitorGain, 0.0), 2.0))
        self.stereoFormat = stereo
        self.player = player
        self.audioFile = file
        self.recordURL = url
        self.engine = engine
        self.peakLevelDB = -120.0
        self.rmsLevelDB = -120.0
        self.appliedGainDB = 0.0
        self.startedAt = Date()
        self.hpAlpha = alpha
        self.hpPrevInput = 0
        self.hpPrevOutput = 0
        self.agcGain = powf(10.0, Float(self.gainDB / 20.0))
        lock.unlock()

        step = "input.installTap"
        input.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
          self?.processTap(buffer)
        }

        // Keep speaker silent until the graph is fully running.
        engine.mainMixerNode.outputVolume = chosenMode == .monitor ? Float(min(max(monitorGain, 0.0), 2.0)) : 0.0

        step = "engine.start"
        try engine.start()

        if chosenMode == .monitor {
          player.play()
        }

        self.installInterruptionObserver()

        let snap = self.currentStatus()
        DispatchQueue.main.async { completion(.success(snap)) }
      } catch {
        self.cleanupAfterFailedStart()
        let ns = error as NSError
        DispatchQueue.main.async {
          completion(.failure(.startFailed("无法启动监听（\(step)）：\(error.localizedDescription) [\(ns.domain) \(ns.code)]")))
        }
      }
    }
  }

  private func cleanupAfterFailedStart() {
    lock.lock()
    let oldEngine = engine
    engine = nil
    player = nil
    audioFile = nil
    startedAt = nil
    lock.unlock()
    oldEngine?.inputNode.removeTap(onBus: 0)
    oldEngine?.stop()
    try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    removeInterruptionObserver()
  }

  /// Runs on the realtime tap thread.
  private func processTap(_ buffer: AVAudioPCMBuffer) {
    guard let channelData = buffer.floatChannelData else { return }
    let frameCount = Int(buffer.frameLength)
    guard frameCount > 0 else { return }

    lock.lock()
    let targetGainLinear = powf(10.0, Float(gainDB / 20.0))
    let gateLinear = powf(10.0, Float(noiseGateDB / 20.0))
    let mode = activeMode
    let stereo = stereoFormat
    let player = self.player
    let file = self.audioFile
    let alpha = hpAlpha
    lock.unlock()

    var hpIn = hpPrevInput
    var hpOut = hpPrevOutput
    var smoothed = agcGain

    let channels = Int(buffer.format.channelCount)
    let src0 = channelData[0]
    let src1 = channels > 1 ? channelData[1] : channelData[0]

    guard let mono = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: buffer.format.sampleRate,
      channels: 1,
      interleaved: false
    )!, frameCapacity: AVAudioFrameCount(frameCount)) else { return }
    mono.frameLength = AVAudioFrameCount(frameCount)
    let outPtr = mono.floatChannelData![0]

    var peak: Float = 0
    var sumSq: Double = 0

    for i in 0..<frameCount {
      let raw: Float = channels > 1 ? (src0[i] + src1[i]) * 0.5 : src0[i]
      // One-pole high-pass (removes rumble / handling noise below ~120 Hz).
      hpOut = alpha * (hpOut + raw - hpIn)
      hpIn = raw
      let hp = hpOut

      let a = abs(hp)
      if a > peak { peak = a }

      // Noise gate + upward AGC toward ~-18 dBFS, bounded by the user gain setting.
      let gateFactor: Float = a > gateLinear ? 1.0 : 0.12
      let targetLevel: Float = 0.125
      let rawGain = a > 1e-6 ? (targetLevel / a) : targetGainLinear
      let desired = min(max(rawGain, targetGainLinear * 0.35), targetGainLinear * 3.0) * gateFactor
      let coeff: Float = desired < smoothed ? 0.35 : 0.002
      smoothed += (desired - smoothed) * coeff

      var s = hp * smoothed
      let asAbs = abs(s)
      if asAbs > 0.75 {
        let ex = asAbs - 0.75
        s = (s > 0 ? 1 : -1) * (0.75 + ex / (1.0 + ex * 6.0))
      }
      s = max(min(s, 0.98), -0.98)
      outPtr[i] = s
      sumSq += Double(s * s)
    }

    hpPrevInput = hpIn
    hpPrevOutput = hpOut
    agcGain = smoothed

    let rms = sqrt(sumSq / Double(frameCount))
    let peakDb = peak > 1e-6 ? 20.0 * log10(Double(peak)) : -120.0
    let rmsDb = rms > 1e-6 ? 20.0 * log10(rms) : -120.0
    let appliedDb = Double(20.0 * log10(max(smoothed, 1e-6)))

    lock.lock()
    peakLevelDB = peakDb
    rmsLevelDB = rmsDb
    appliedGainDB = appliedDb
    let shouldEmit = CFAbsoluteTimeGetCurrent() - lastMeterEmit >= 0.25
    if shouldEmit { lastMeterEmit = CFAbsoluteTimeGetCurrent() }
    let snapshot = shouldEmit ? snapshotLocked() : nil
    lock.unlock()

    // Write processed mono PCM16 to WAV.
    if let file = file,
      let pcm16 = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frameCount)) {
      pcm16.frameLength = AVAudioFrameCount(frameCount)
      let dst = pcm16.int16ChannelData![0]
      for i in 0..<frameCount {
        dst[i] = Int16(max(-1.0, min(1.0, outPtr[i])) * 32767.0)
      }
      try? file.write(from: pcm16)
    }

    // Live monitoring: schedule the processed buffer to the speaker (monitor mode only).
    if mode == .monitor, let player = player, let stereo = stereo,
      let stereoBuf = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: AVAudioFrameCount(frameCount)) {
      stereoBuf.frameLength = AVAudioFrameCount(frameCount)
      let l = stereoBuf.floatChannelData![0]
      let r = stereoBuf.floatChannelData![1]
      for i in 0..<frameCount {
        l[i] = outPtr[i]
        r[i] = outPtr[i]
      }
      player.scheduleBuffer(stereoBuf, completionHandler: nil)
    }

    if let snapshot = snapshot {
      onMeterEvent?(snapshot)
    }
  }

  func stop(reason: String = "用户停止") -> [String: Any] {
    lock.lock()
    let oldEngine = engine
    let oldPlayer = player
    engine = nil
    player = nil
    let url = recordURL
    audioFile = nil
    startedAt = nil
    lock.unlock()

    oldPlayer?.stop()
    if let oldEngine = oldEngine {
      oldEngine.inputNode.removeTap(onBus: 0)
      oldEngine.stop()
    }
    try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    removeInterruptionObserver()

    var result = currentStatus()
    result["running"] = false
    result["outputPath"] = url?.path ?? ""
    result["stoppedReason"] = reason
    onMeterEvent?(result)
    return result
  }

  private func installInterruptionObserver() {
    removeInterruptionObserver()
    interruptionObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { [weak self] notification in
      guard let info = notification.userInfo,
        let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
        let type = AVAudioSession.InterruptionType(rawValue: raw)
      else { return }
      if type == .began {
        _ = self?.stop(reason: "系统音频中断（如来电或语音唤醒）")
      }
    }
  }

  private func removeInterruptionObserver() {
    if let observer = interruptionObserver {
      NotificationCenter.default.removeObserver(observer)
      interruptionObserver = nil
    }
  }
}
