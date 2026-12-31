import Flutter
import Foundation

final class FieldMonitorPlugin {
  static let shared = FieldMonitorPlugin()

  static let methodChannelName = "com.soundtitle.soundtitle/field_monitor"
  static let eventChannelName = "com.soundtitle.soundtitle/field_monitor_events"

  private var eventSink: FlutterEventSink?

  private init() {}

  func register(with messenger: FlutterBinaryMessenger) {
    let methodChannel = FlutterMethodChannel(name: Self.methodChannelName, binaryMessenger: messenger)
    methodChannel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }

    let eventChannel = FlutterEventChannel(name: Self.eventChannelName, binaryMessenger: messenger)
    eventChannel.setStreamHandler(self)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "getStatus":
      result(FieldMonitorEngine.shared.currentStatus())
    case "updateSettings":
      FieldMonitorEngine.shared.updateSettings(
        gainDb: args["gainDb"] as? Double,
        noiseGateDb: args["noiseGateDb"] as? Double,
        monitorGain: args["monitorGain"] as? Double
      )
      if let monitorGain = args["monitorGain"] as? Double {
        FieldMonitorEngine.shared.setMonitorVolume(monitorGain)
      }
      result(FieldMonitorEngine.shared.currentStatus())
    case "start":
      let mode = args["mode"] as? String ?? "monitor"
      let gainDb = args["gainDb"] as? Double ?? 18.0
      let noiseGateDb = args["noiseGateDb"] as? Double ?? -62.0
      let monitorGain = args["monitorGain"] as? Double ?? 1.0
      FieldMonitorEngine.shared.start(
        mode: mode,
        gainDb: gainDb,
        noiseGateDb: noiseGateDb,
        monitorGain: monitorGain
      ) { outcome in
        switch outcome {
        case .success(let snap):
          DispatchQueue.main.async { result(snap) }
        case .failure(let message):
          DispatchQueue.main.async {
            result(FlutterError(code: "FIELD_MONITOR_START_FAILED", message: message, details: nil))
          }
        }
      }
    case "stop":
      let reason = args["reason"] as? String ?? "用户停止"
      result(FieldMonitorEngine.shared.stop(reason: reason))
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

extension FieldMonitorPlugin: FlutterStreamHandler {
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    FieldMonitorEngine.shared.onMeterEvent = { [weak self] payload in
      DispatchQueue.main.async {
        self?.eventSink?(payload)
      }
    }
    DispatchQueue.main.async { [weak self] in
      self?.eventSink?(FieldMonitorEngine.shared.currentStatus())
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    FieldMonitorEngine.shared.onMeterEvent = nil
    return nil
  }
}
