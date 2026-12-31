import Flutter
import Foundation
import AVFoundation
import UIKit

final class FieldMonitorPlugin: NSObject {
  static let shared = FieldMonitorPlugin()

  static let methodChannelName = "com.soundtitle.soundtitle/field_monitor"
  static let eventChannelName = "com.soundtitle.soundtitle/field_monitor_events"

  private var eventSink: FlutterEventSink?
  private var player: AVAudioPlayer?

  private override init() {
    super.init()
  }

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
        case .failure(let err):
          DispatchQueue.main.async {
            let msg: String
            if case .startFailed(let text) = err {
              msg = text
            } else {
              msg = String(describing: err)
            }
            result(FlutterError(code: "FIELD_MONITOR_START_FAILED", message: msg, details: nil))
          }
        }
      }
    case "stop":
      let reason = args["reason"] as? String ?? "用户停止"
      let stopped = FieldMonitorEngine.shared.stop(reason: reason)
      result(stopped)
    case "enhanceRecording":
      guard let path = args["path"] as? String, FileManager.default.fileExists(atPath: path) else {
        result(FlutterError(code: "FILE_NOT_FOUND", message: "找不到该录音文件", details: nil))
        return
      }
      let nrDb = args["noiseReductionDb"] as? Double ?? 18.0
      let targetDb = args["targetLevelDb"] as? Double ?? -16.0
      DispatchQueue.global(qos: .userInitiated).async {
        let outcome = FieldMonitorEnhancer.enhance(
          sourceURL: URL(fileURLWithPath: path),
          noiseReductionDB: nrDb,
          gainTargetDB: targetDb
        )
        DispatchQueue.main.async {
          switch outcome {
          case .success(let cleanPath):
            result(["cleanPath": cleanPath, "ok": true])
          case .failure(let err):
            var msg = "降噪处理失败"
            if case .enhanceFailed(let text) = err { msg = text } else { msg = String(describing: err) }
            result(FlutterError(code: "ENHANCE_FAILED", message: msg, details: nil))
          }
        }
      }
    case "listRecordings":
      let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("field-recordings", isDirectory: true)
      let urls = (try? FileManager.default.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey], options: .skipsHiddenFiles
      )) ?? []
      var items: [[String: Any]] = []
      for u in urls where u.pathExtension.lowercased() == "wav" {
        let vals = try? u.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
        let name = u.lastPathComponent
        let cleanSibling = u.deletingLastPathComponent().appendingPathComponent(
          u.deletingPathExtension().lastPathComponent + "_clean.wav"
        )
        let hasClean = FileManager.default.fileExists(atPath: cleanSibling.path)
        items.append([
          "name": name,
          "path": u.path,
          "sizeBytes": vals?.fileSize ?? 0,
          "createdAtMs": Int64((vals?.creationDate ?? Date()).timeIntervalSince1970 * 1000),
          "isEnhanced": name.hasSuffix("_clean.wav"),
          "enhancedPath": hasClean ? cleanSibling.path : "",
        ])
      }
      items.sort { ($0["createdAtMs"] as? Int64 ?? 0) > ($1["createdAtMs"] as? Int64 ?? 0) }
      result(Array(items.prefix(30)))
    case "playRecording":
      guard let path = args["path"] as? String, FileManager.default.fileExists(atPath: path) else {
        result(FlutterError(code: "FILE_NOT_FOUND", message: "找不到该录音文件", details: nil))
        return
      }
      do {
        stopPlayback()
        let session = AVAudioSession.sharedInstance()
        // defaultToSpeaker / overrideOutputAudioPort only apply to .playAndRecord (not .playback).
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.overrideOutputAudioPort(.speaker)
        try session.setActive(true)
        let p = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
        p.volume = 1.0
        p.prepareToPlay()
        p.play()
        player = p
        result(["playing": true, "durationSeconds": p.duration])
      } catch {
        result(FlutterError(code: "PLAY_FAILED", message: "播放失败：\(error.localizedDescription)", details: nil))
      }
    case "stopPlayback":
      stopPlayback()
      result(["playing": false])
    case "shareRecording":
      guard let path = args["path"] as? String, FileManager.default.fileExists(atPath: path) else {
        result(FlutterError(code: "FILE_NOT_FOUND", message: "找不到该录音文件", details: nil))
        return
      }
      DispatchQueue.main.async {
        let vc = UIActivityViewController(
          activityItems: [URL(fileURLWithPath: path)],
          applicationActivities: nil
        )
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController {
          var top = root
          while let presented = top.presentedViewController { top = presented }
          vc.popoverPresentationController?.sourceView = top.view
          vc.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
          top.present(vc, animated: true)
        }
        result(["shared": true])
      }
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


extension FieldMonitorPlugin {
  fileprivate func stopPlayback() {
    player?.stop()
    player = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
  }
}
