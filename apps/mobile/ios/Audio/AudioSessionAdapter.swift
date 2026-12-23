import Foundation
#if os(iOS)
import AVFoundation
#if canImport(AVFAudio)
import AVFAudio
#endif
#endif

/// Thin iOS AVAudioSession adapter for SoundTitle.
/// Does not replicate Rust Core logic or bypass the Green Key Gate.
final class AudioSessionAdapter {
  static let shared = AudioSessionAdapter()
  static let micSettingsHint = "系统设置 > SoundTitle > 麦克风"
  static let micDeniedMessage = "未获得麦克风权限，请前往系统设置 > SoundTitle > 麦克风开启。"
  static let gateRequiredMessage = "后台入口无法绕过绿钥匙 Gate，请在主应用中完成校验。"

  private static let micRequestedOnceKey = "soundtitle.mic_permission_requested_once"
  private let defaults: UserDefaults
  private var observersInstalled = false
  private var isActive = false

  var onStatusEvent: (([String: Any]) -> Void)?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  deinit {
    #if os(iOS)
    NotificationCenter.default.removeObserver(self)
    #endif
  }

  func currentMicPermissionStatus() -> String {
    #if os(iOS)
    if #available(iOS 17.0, *) {
      switch AVAudioApplication.shared.recordPermission {
      case .granted:
        return "granted"
      case .denied:
        return "permanently_denied"
      case .undetermined:
        return "not_determined"
      @unknown default:
        return "unknown"
      }
    } else {
      switch AVAudioSession.sharedInstance().recordPermission {
      case .granted:
        return "granted"
      case .denied:
        return "permanently_denied"
      case .undetermined:
        return "not_determined"
      @unknown default:
        return "unknown"
      }
    }
    #else
    return "unavailable"
    #endif
  }

  func buildPermissionState() -> [String: Any] {
    let status = currentMicPermissionStatus()
    let needsSettings = (status == "denied" || status == "permanently_denied")
    return [
      "microphone": status,
      "microphoneNeedsSettings": needsSettings,
      "microphoneSettingsHint": Self.micSettingsHint,
      "notifications": "managed_by_ios_system",
      "notificationsNeedsSettings": false,
      "notificationsSettingsHint": "系统设置 > SoundTitle > 通知",
    ]
  }

  func requestMicrophonePermissionSafe(
    userInitiated: Bool,
    completion: @escaping ([String: Any]) -> Void
  ) {
    let status = currentMicPermissionStatus()
    if status == "granted" {
      var state = buildPermissionState()
      state["promptShown"] = false
      completion(state)
      return
    }

    let requestedOnce = defaults.bool(forKey: Self.micRequestedOnceKey)
    // Never loop permission prompts once denied or already requested non-interactively.
    if status == "denied" || status == "permanently_denied" || (requestedOnce && !userInitiated) {
      var state = buildPermissionState()
      state["promptShown"] = false
      state["message"] = Self.micDeniedMessage
      completion(state)
      return
    }

    #if os(iOS)
    defaults.set(true, forKey: Self.micRequestedOnceKey)
    let handleResult: (Bool) -> Void = { [weak self] granted in
      DispatchQueue.main.async {
        guard let self = self else { return }
        var state = self.buildPermissionState()
        state["promptShown"] = true
        if !granted {
          state["message"] = Self.micDeniedMessage
        }
        self.onStatusEvent?([
          "event": "permission_changed",
          "permission": "microphone",
          "granted": granted,
        ])
        completion(state)
      }
    }
    if #available(iOS 17.0, *) {
      AVAudioApplication.requestRecordPermission(completionHandler: handleResult)
    } else {
      AVAudioSession.sharedInstance().requestRecordPermission(handleResult)
    }
    #else
    var state = buildPermissionState()
    state["promptShown"] = false
    state["message"] = "当前平台不支持麦克风权限请求"
    completion(state)
    #endif
  }

  func configureAndActivate(mode: String) -> [String: Any] {
    return [
      "ok": false,
      "action": mode,
      "code": "gate_required",
      "message": Self.gateRequiredMessage,
      "requiresGateCheck": true,
      "gateBypassed": false,
    ]

    /* Activation remains disabled until native code consumes a trusted,
     * one-time Rust-issued Gate token bound to this operation and audio session.
     */
    guard currentMicPermissionStatus() == "granted" else {
      return [
        "ok": false,
        "action": mode,
        "code": "mic_permission_denied",
        "message": Self.micDeniedMessage,
        "needsSettings": true,
        "settingsPathHint": Self.micSettingsHint,
        "gateBypassed": false,
      ]
    }

    #if os(iOS)
    installObserversIfNeeded()
    let session = AVAudioSession.sharedInstance()
    do {
      #if compiler(>=6.2)
      let categoryOptions: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP]
      #else
      let categoryOptions: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetooth]
      #endif
      try session.setCategory(
        .playAndRecord,
        mode: .voiceChat,
        options: categoryOptions
      )
      try session.setActive(true, options: [])
      isActive = true
      let okMessage = (mode == "record")
        ? "已启动主动录音音频会话（原始音频与声纹锁隔离）"
        : "已启动监听音频会话（待 Echo Gate 与声纹校验）"
      return [
        "ok": true,
        "action": mode,
        "status": "started",
        "message": okMessage,
        "gateBypassed": false,
      ]
    } catch {
      isActive = false
      return [
        "ok": false,
        "action": mode,
        "code": "audio_session_error",
        "message": "启动音频会话失败：\(error.localizedDescription)",
        "retryable": true,
        "gateBypassed": false,
      ]
    }
    #else
    return [
      "ok": false,
      "action": mode,
      "code": "unsupported_platform",
      "message": "当前平台不支持 AVAudioSession",
      "gateBypassed": false,
    ]
    #endif
  }

  func deactivate(reason: String) -> [String: Any] {
    isActive = false
    #if os(iOS)
    do {
      try AVAudioSession.sharedInstance().setActive(
        false,
        options: [.notifyOthersOnDeactivation]
      )
      return ["ok": true, "message": reason]
    } catch {
      return [
        "ok": false,
        "code": "audio_session_deactivate_error",
        "message": "停用音频会话时发生错误：\(error.localizedDescription)",
      ]
    }
    #else
    return ["ok": true, "message": reason]
    #endif
  }

  #if os(iOS)
  private func installObserversIfNeeded() {
    guard !observersInstalled else { return }
    observersInstalled = true
    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleInterruption(_:)),
      name: AVAudioSession.interruptionNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleRouteChange(_:)),
      name: AVAudioSession.routeChangeNotification,
      object: nil
    )
  }

  @objc private func handleInterruption(_ notification: Notification) {
    guard let info = notification.userInfo,
      let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
      let type = AVAudioSession.InterruptionType(rawValue: typeRaw)
    else {
      return
    }

    switch type {
    case .began:
      onStatusEvent?([
        "event": "audio_interruption",
        "phase": "began",
        "message": "音频会话被系统中断，已暂停",
      ])
    case .ended:
      let optionRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
      let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionRaw)
        .contains(.shouldResume)
      if shouldResume && isActive {
        do {
          try AVAudioSession.sharedInstance().setActive(true, options: [])
          onStatusEvent?([
            "event": "audio_interruption",
            "phase": "resumed",
            "message": "系统中断结束，音频会话已恢复",
          ])
        } catch {
          onStatusEvent?([
            "event": "audio_interruption",
            "phase": "resume_failed",
            "message": "中断后恢复音频会话失败：\(error.localizedDescription)",
          ])
        }
      } else {
        onStatusEvent?([
          "event": "audio_interruption",
          "phase": "ended",
          "message": "系统中断已结束，请按需重新发起操作",
        ])
      }
    @unknown default:
      break
    }
  }

  @objc private func handleRouteChange(_ notification: Notification) {
    guard let info = notification.userInfo,
      let reasonRaw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw)
    else {
      return
    }

    let routeDescription: String
    switch reason {
    case .newDeviceAvailable:
      routeDescription = "检测到新音频设备，路由已切换"
    case .oldDeviceUnavailable:
      routeDescription = "原音频设备已断开，路由已切换"
    case .override:
      routeDescription = "音频输出路由已变更"
    default:
      routeDescription = "音频路由发生变化"
    }
    onStatusEvent?([
      "event": "audio_route_changed",
      "reason": reason.rawValue,
      "message": routeDescription,
    ])
  }
  #endif
}
