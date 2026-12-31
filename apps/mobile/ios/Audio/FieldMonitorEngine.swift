import AVFoundation
import AudioToolbox
import Foundation

/// Headphone-free field monitor and high-gain recorder for Vincham Setting.
/// Graph: inputNode -> AVAudioUnitEQ (high-pass 110Hz + presence peaking)
///        -> AVAudioUnitEffect (Apple DynamicsProcessor: noise gate expansion + peak compression + makeup gain)
///        -> passNode (recording tap reads full-level processed audio here)
///        -> mainMixerNode (outputVolume mutes speaker in record-only mode)
///        -> outputNode (speaker via defaultToSpeaker, no headphones required).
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
  private var eq: AVAudioUnitEQ?
  private var dyn: AVAudioUnitEffect?
  private var passNode: AVAudioUnitEQ?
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
    if let monitorGain = monitorGain { monitorVolume = Float(min(max(monitorGain, 0.0), 2.0)) }
    applyDspParametersLocked()
  }

  private func applyDspParametersLocked() {
    guard let eq = eq, let dyn = dyn else { return }
    let preGain = Float(min(gainDB * 0.6, 24.0))
    let makeupGain = Float(max(gainDB * 0.4, 0.0))
    for band in eq.bands {
      if band.filterType == .parametric {
        band.gain = preGain
        band.bypass = false
      }
    }
    let gateDb = Float(noiseGateDB)
    let params = dyn.auAudioUnit.parameterTree?.allParameters ?? []
    for p in params {
      switch p.address {
      case AUParameterAddress(kDynamicsProcessorParam_OverallGain):
        p.value = makeupGain
      case AUParameterAddress(kDynamicsProcessorParam_Threshold):
        p.value = -24.0
      case AUParameterAddress(kDynamicsProcessorParam_HeadRoom):
        p.value = 5.0
      case AUParameterAddress(kDynamicsProcessorParam_ExpansionThreshold):
        p.value = gateDb
      case AUParameterAddress(kDynamicsProcessorParam_ExpansionRatio):
        p.value = 3.0
      case AUParameterAddress(kDynamicsProcessorParam_AttackTime):
        p.value = 0.01
      case AUParameterAddress(kDynamicsProcessorParam_ReleaseTime):
        p.value = 0.12
      default:
        break
      }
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
      updateSettings(gainDb: gainDb, noiseGateDb: noiseGateDb, monitorGain: monitorGain)
      let snap = snapshotLocked()
      lock.unlock()
      completion(.success(snap))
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
      do {
        if chosenMode == .monitor {
          // voiceChat mode provides system acoustic echo cancellation to suppress speaker feedback.
          try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.defaultToSpeaker, .allowBluetoothHFP]
          )
          try session.overrideOutputAudioPort(.speaker)
        } else {
          // Measurement mode disables OS AGC/voice gate so software DSP gets the raw quiet signal.
          try session.setCategory(.playAndRecord, mode: .measurement, options: [.allowBluetoothHFP])
        }
        try session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)

        if session.isInputGainSettable {
          let target = min(max(session.inputGain + Float(gainDb / 50.0), 0.0), 1.0)
          try? session.setInputGain(target)
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        // Use outputFormat(forBus: 0) on inputNode: inputFormat(forBus: 0) on iOS inputNode
        // can report hardware input topology (or 0 Hz before graph start), causing -10868.
        var hwFormat = input.outputFormat(forBus: 0)
        if hwFormat.sampleRate <= 0 || hwFormat.channelCount == 0 {
          let rate = session.sampleRate > 0 ? session.sampleRate : 48000.0
          hwFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        }
        // Let AVAudioEngine negotiate native sample-rate/channel conversion on internal links (format: nil).
        let tapSampleRate = session.sampleRate > 0 ? session.sampleRate : hwFormat.sampleRate

        let eq = AVAudioUnitEQ(numberOfBands: 2)
        eq.bands[0].filterType = .highPass
        eq.bands[0].frequency = 110.0
        eq.bands[0].bypass = false

        eq.bands[1].filterType = .parametric
        eq.bands[1].frequency = 1800.0
        eq.bands[1].bandwidth = 1.2
        eq.bands[1].bypass = false

        let dynDesc = AudioComponentDescription(
          componentType: kAudioUnitType_Effect,
          componentSubType: kAudioUnitSubType_DynamicsProcessor,
          componentManufacturer: kAudioUnitManufacturer_Apple,
          componentFlags: 0,
          componentFlagsMask: 0
        )
        let dyn = AVAudioUnitEffect(audioComponentDescription: dynDesc)
        let pass = AVAudioUnitEQ(numberOfBands: 0)

        engine.attach(eq)
        engine.attach(dyn)
        engine.attach(pass)
        // format: nil = engine negotiates mono/stereo & sample-rate automatically per node.
        engine.connect(input, to: eq, format: nil)
        engine.connect(eq, to: dyn, format: nil)
        engine.connect(dyn, to: pass, format: nil)
        engine.connect(pass, to: engine.mainMixerNode, format: nil)

        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
          .appendingPathComponent("field-recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date())
          .replacingOccurrences(of: ":", with: "-")
        let url = dir.appendingPathComponent("monitor_\(stamp).wav")
        let wavSettings: [String: Any] = [
          AVFormatIDKey: kAudioFormatLinearPCM,
          AVSampleRateKey: tapSampleRate,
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

        lock.lock()
        activeMode = chosenMode
        self.gainDB = min(max(gainDb, 0.0), 42.0)
        self.noiseGateDB = min(max(noiseGateDb, -80.0), -20.0)
        self.monitorVolume = Float(min(max(monitorGain, 0.0), 2.0))
        self.eq = eq
        self.dyn = dyn
        self.passNode = pass
        self.audioFile = file
        self.recordURL = url
        self.engine = engine
        self.peakLevelDB = -120.0
        self.rmsLevelDB = -120.0
        self.appliedGainDB = 0.0
        self.startedAt = Date()
        self.lastMeterEmit = CFAbsoluteTimeGetCurrent()
        applyDspParametersLocked()
        lock.unlock()

        let monoWriteFormat = AVAudioFormat(
          commonFormat: .pcmFormatFloat32,
          sampleRate: tapSampleRate,
          channels: 1,
          interleaved: false
        )!
        // format: nil for tap uses the node's native connection format (mono or stereo handled in writeTap).
        pass.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
          self?.writeTap(buffer, monoFormat: monoWriteFormat, file: file)
        }

        engine.mainMixerNode.outputVolume = chosenMode == .monitor ? self.monitorVolume : 0.0
        try engine.start()
        installObservers()

        let snap = currentStatus()
        DispatchQueue.main.async { completion(.success(snap)) }
      } catch {
        self.cleanupGraphLocked()
        DispatchQueue.main.async {
          completion(.failure(.startFailed("无法启动监听：\(error.localizedDescription)")))
        }
      }
    }
  }

  private func cleanupGraphLocked() {
    lock.lock()
    let oldEngine = engine
    let oldPass = passNode
    engine = nil
    eq = nil
    dyn = nil
    passNode = nil
    audioFile = nil
    startedAt = nil
    lock.unlock()

    if let oldPass = oldPass {
      oldPass.removeTap(onBus: 0)
    }
    oldEngine?.stop()
  }

  private func writeTap(_ buffer: AVAudioPCMBuffer, monoFormat: AVAudioFormat, file: AVAudioFile) {
    guard let channelData = buffer.floatChannelData else { return }
    let frameCount = Int(buffer.frameLength)
    guard frameCount > 0,
      let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frameCount))
    else { return }
    mono.frameLength = AVAudioFrameCount(frameCount)

    let channels = Int(buffer.format.channelCount)
    let src0 = channelData[0]
    let src1 = channels > 1 ? channelData[1] : channelData[0]
    let outPtr = mono.floatChannelData![0]
    var sumSq: Double = 0.0
    var peak: Float = 0.0

    for i in 0..<frameCount {
      let v = channels > 1 ? (src0[i] + src1[i]) * 0.5 : src0[i]
      outPtr[i] = v
      let a = abs(v)
      if a > peak { peak = a }
      sumSq += Double(v * v)
    }

    let rms = sqrt(sumSq / Double(frameCount))
    let rmsDb = rms > 1e-6 ? 20.0 * log10(rms) : -120.0
    let peakDb = peak > 1e-6 ? 20.0 * log10(Double(peak)) : -120.0

    lock.lock()
    peakLevelDB = peakDb
    rmsLevelDB = rmsDb
    appliedGainDB = gainDB
    let shouldEmit = CFAbsoluteTimeGetCurrent() - lastMeterEmit >= 0.25
    if shouldEmit { lastMeterEmit = CFAbsoluteTimeGetCurrent() }
    let snapshot = shouldEmit ? snapshotLocked() : nil
    let isRunning = engine != nil
    lock.unlock()

    if isRunning,
      let pcm16 = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frameCount)) {
      pcm16.frameLength = AVAudioFrameCount(frameCount)
      let dst = pcm16.int16ChannelData![0]
      for i in 0..<frameCount {
        dst[i] = Int16(max(-1.0, min(1.0, outPtr[i])) * 32767.0)
      }
      try? file.write(from: pcm16)
    }

    if let snapshot = snapshot {
      onMeterEvent?(snapshot)
    }
  }

  func stop(reason: String = "用户停止") -> [String: Any] {
    lock.lock()
    let oldEngine = engine
    let oldPass = passNode
    engine = nil
    eq = nil
    dyn = nil
    passNode = nil
    let url = recordURL
    audioFile = nil
    startedAt = nil
    lock.unlock()

    if let oldPass = oldPass {
      oldPass.removeTap(onBus: 0)
    }
    oldEngine?.stop()

    let session = AVAudioSession.sharedInstance()
    try? session.setActive(false, options: [.notifyOthersOnDeactivation])
    removeObservers()

    var result = currentStatus()
    result["running"] = false
    result["outputPath"] = url?.path ?? ""
    result["stoppedReason"] = reason
    onMeterEvent?(result)
    return result
  }

  private func installObservers() {
    removeObservers()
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

  private func removeObservers() {
    if let observer = interruptionObserver {
      NotificationCenter.default.removeObserver(observer)
      interruptionObserver = nil
    }
  }
}
