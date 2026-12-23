import Flutter
import Security
import UIKit
#if canImport(WidgetKit)
import WidgetKit
#endif

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let methodChannelName = "com.soundtitle.soundtitle/platform"
  private static let eventChannelName = "com.soundtitle.soundtitle/platform_events"
  private static let appGroupSuite = "group.com.soundtitle.soundtitle"
  private static let urlScheme = "soundtitle"
  private static let urlHost = "action"

  private static let vaultKeyService = "com.soundtitle.soundtitle.vault"
  private static let vaultKeyAccount = "totp-vault-key-v1"
  private static let vaultKeyLock = NSLock()

  private static let actionListen = "listen"
  private static let actionRecord = "record"
  private static let actionLockStatus = "lock_status"
  private static let allowedActions: Set<String> = [
    actionListen,
    actionRecord,
    actionLockStatus,
  ]

  private static let shortcutPrefix = "com.soundtitle.soundtitle.action."
  private static let keyLabelStorageKey = "soundtitle.key_color_label"
  private static let keyIsGreenStorageKey = "soundtitle.key_is_green"
  private static let listenLabelStorageKey = "soundtitle.listen_label"
  private static let recordLabelStorageKey = "soundtitle.record_label"
  private static let lastHintStorageKey = "soundtitle.last_hint"
  private static let pendingActionStorageKey = "soundtitle.pending_action"
  private static let pendingSourceStorageKey = "soundtitle.pending_source"
  private static let pendingTimestampStorageKey = "soundtitle.pending_timestamp_ms"
  private static let defaultHint = "操作将由主应用进行权限与 Gate 校验"

  private var channelsConfigured = false
  private var eventSink: FlutterEventSink?
  private var pendingActionEvent: [String: Any]?

  private var sharedDefaults: UserDefaults {
    UserDefaults(suiteName: Self.appGroupSuite) ?? .standard
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    AudioSessionAdapter.shared.onStatusEvent = { [weak self] payload in
      self?.emitEvent(payload)
    }
    if let url = launchOptions?[.url] as? URL {
      _ = handleIncomingURL(url)
    }
    if let shortcutItem = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem {
      handleShortcutItem(shortcutItem)
    }
    consumeQueuedIntentFromDefaults()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    super.applicationDidBecomeActive(application)
    consumeQueuedIntentFromDefaults()
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if handleIncomingURL(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  override func application(
    _ application: UIApplication,
    performActionFor shortcutItem: UIApplicationShortcutItem,
    completionHandler: @escaping (Bool) -> Void
  ) {
    let handled = handleShortcutItem(shortcutItem)
    completionHandler(handled)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard !channelsConfigured,
      let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SoundTitlePlatform")
    else {
      return
    }
    channelsConfigured = true
    let messenger = registrar.messenger()

    let methodChannel = FlutterMethodChannel(
      name: Self.methodChannelName,
      binaryMessenger: messenger
    )
    methodChannel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }

    let eventChannel = FlutterEventChannel(
      name: Self.eventChannelName,
      binaryMessenger: messenger
    )
    eventChannel.setStreamHandler(self)
  }

  /// Returns the base64 of the 32-byte vault key, creating it in the Keychain on first use.
  private static func loadOrCreateVaultKey() -> String? {
    vaultKeyLock.lock()
    defer { vaultKeyLock.unlock() }
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: vaultKeyService,
      kSecAttrAccount as String: vaultKeyAccount,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let found = SecItemCopyMatching(query as CFDictionary, &item)
    if found == errSecSuccess {
      guard let data = item as? Data, data.count == 32 else {
        return nil
      }
      return data.base64EncodedString()
    }
    if found != errSecItemNotFound {
      return nil
    }
    var bytes = Data(count: 32)
    let randomStatus = bytes.withUnsafeMutableBytes { buffer -> OSStatus in
      guard let base = buffer.baseAddress else {
        return errSecParam
      }
      return SecRandomCopyBytes(kSecRandomDefault, 32, base)
    }
    guard randomStatus == errSecSuccess else {
      return nil
    }
    let attributes: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: vaultKeyService,
      kSecAttrAccount as String: vaultKeyAccount,
      kSecValueData as String: bytes,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let added = SecItemAdd(attributes as CFDictionary, nil)
    guard added == errSecSuccess else {
      return nil
    }
    return bytes.base64EncodedString()
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "getCapabilities":
      let supportsControlWidget: Bool
      if #available(iOS 18.0, *) {
        supportsControlWidget = true
      } else {
        supportsControlWidget = false
      }
      let supportsAppIntents: Bool
      if #available(iOS 16.0, *) {
        supportsAppIntents = true
      } else {
        supportsAppIntents = false
      }
      result([
        "platform": "ios",
        "supportsBackgroundAudio": true,
        "supportsAppIntents": false,
        "supportsControlWidget": false,
        "supportsWidgetKit": false,
        "supportsQuickActions": false,
        "supportsActionButton": false,
        "settingsPathHint": AudioSessionAdapter.micSettingsHint,
      ])
    case "getPermissionState":
      result(AudioSessionAdapter.shared.buildPermissionState())
    case "requestMicrophonePermission":
      let userInitiated = args["userInitiated"] as? Bool ?? true
      AudioSessionAdapter.shared.requestMicrophonePermissionSafe(userInitiated: userInitiated) { state in
        result(state)
      }
    case "openAppSettings":
      result(openAppSettings())
    case "performAction":
      let action = args["action"] as? String ?? ""
      result(handlePlatformAction(action: action))
    case "getOrCreateVaultKey":
      if let key = Self.loadOrCreateVaultKey() {
        result(key)
      } else {
        result(
          FlutterError(
            code: "vault_key_unavailable",
            message: "device vault key is unavailable",
            details: nil
          )
        )
      }
    case "stopAudioService":
      let reason = args["reason"] as? String ?? "用户已停止"
      let outcome = AudioSessionAdapter.shared.deactivate(reason: reason)
      saveSnapshot(listenLabel: "监听关闭", recordLabel: "未在录音", hint: reason)
      result(outcome)
    case "consumePendingAction":
      consumeQueuedIntentFromDefaults()
      let pending = pendingActionEvent
      pendingActionEvent = nil
      result(pending)
    case "updateWidgetSnapshot":
      let keyLabel = args["keyColorLabel"] as? String ?? "红钥匙"
      let isGreen = args["isGreenKey"] as? Bool ?? false
      let listenLabel = args["listenLabel"] as? String ?? "监听关闭"
      let recordLabel = args["recordLabel"] as? String ?? "未在录音"
      let lastHint = args["lastHint"] as? String ?? Self.defaultHint
      saveSnapshot(
        keyLabel: keyLabel,
        isGreen: isGreen,
        listenLabel: listenLabel,
        recordLabel: recordLabel,
        hint: lastHint
      )
      result(true)
    case "getLastActionFeedback":
      result([
        "keyColorLabel": sharedDefaults.string(forKey: Self.keyLabelStorageKey) ?? "红钥匙",
        "listenLabel": sharedDefaults.string(forKey: Self.listenLabelStorageKey) ?? "监听关闭",
        "recordLabel": sharedDefaults.string(forKey: Self.recordLabelStorageKey) ?? "未在录音",
        "lastHint": sharedDefaults.string(forKey: Self.lastHintStorageKey) ?? Self.defaultHint,
      ])
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handlePlatformAction(action: String) -> [String: Any] {
    guard Self.allowedActions.contains(action) else {
      let message = "无效动作: \(action)"
      saveSnapshot(hint: message)
      emitFeedback(action: action, ok: false, message: message)
      return [
        "ok": false,
        "action": action,
        "code": "invalid_action",
        "message": message,
        "retryable": false,
        "gateBypassed": false,
      ]
    }

    if action == Self.actionLockStatus {
      let keyLabel = sharedDefaults.string(forKey: Self.keyLabelStorageKey) ?? "红钥匙"
      let listenLabel = sharedDefaults.string(forKey: Self.listenLabelStorageKey) ?? "监听关闭"
      let message = "当前锁状态：\(keyLabel) · \(listenLabel)"
      saveSnapshot(hint: message)
      emitFeedback(action: action, ok: true, message: message)
      return [
        "ok": true,
        "action": action,
        "status": "displayed",
        "message": message,
        "gateBypassed": false,
      ]
    }

    let outcome: [String: Any] = [
      "ok": false,
      "action": action,
      "code": "gate_required",
      "message": AudioSessionAdapter.gateRequiredMessage,
      "requiresGateCheck": true,
      "gateBypassed": false,
    ]
    let ok = outcome["ok"] as? Bool ?? false
    let message = outcome["message"] as? String ?? Self.defaultHint
    if ok {
      let listenLabel = (action == Self.actionRecord) ? "监听关闭" : "监听中"
      let recordLabel = (action == Self.actionRecord) ? "录音中" : "未在录音"
      saveSnapshot(listenLabel: listenLabel, recordLabel: recordLabel, hint: message)
    } else {
      saveSnapshot(hint: message)
    }
    emitFeedback(action: action, ok: ok, message: message)
    return outcome
  }

  @discardableResult
  private func handleIncomingURL(_ url: URL) -> Bool {
    guard url.scheme == Self.urlScheme, url.host == Self.urlHost else {
      return false
    }
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let action = url.pathComponents.dropFirst().first ?? ""
    let source = components?.queryItems?.first(where: { $0.name == "source" })?.value ?? "deep_link"
    queueActionRequest(action: action, source: source)
    return true
  }

  @discardableResult
  private func handleShortcutItem(_ item: UIApplicationShortcutItem) -> Bool {
    guard item.type.hasPrefix(Self.shortcutPrefix) else {
      return false
    }
    let action = String(item.type.dropFirst(Self.shortcutPrefix.count))
    queueActionRequest(action: action, source: "quick_action")
    return true
  }

  private func consumeQueuedIntentFromDefaults() {
    guard let action = sharedDefaults.string(forKey: Self.pendingActionStorageKey),
      !action.isEmpty
    else {
      return
    }
    let source = sharedDefaults.string(forKey: Self.pendingSourceStorageKey) ?? "app_intent"
    sharedDefaults.removeObject(forKey: Self.pendingActionStorageKey)
    sharedDefaults.removeObject(forKey: Self.pendingSourceStorageKey)
    sharedDefaults.removeObject(forKey: Self.pendingTimestampStorageKey)
    queueActionRequest(action: action, source: source)
  }

  private func queueActionRequest(action: String, source: String) {
    guard Self.allowedActions.contains(action) else {
      let message = "不支持的系统入口动作: \(action)"
      saveSnapshot(hint: message)
      emitFeedback(action: action, ok: false, message: message)
      return
    }
    // External entries only forward an action request to Flutter/Rust; never bypass Green Key Gate.
    let hint: String
    switch action {
    case Self.actionListen:
      hint = "已收到监听请求，等待权限与 Gate 校验"
    case Self.actionRecord:
      hint = "已收到录音请求，等待权限与 Gate 校验"
    default:
      hint = "正在查看声纹锁与 Gate 状态"
    }
    let payload: [String: Any] = [
      "event": "action_requested",
      "action": action,
      "source": source,
      "requiresGateCheck": true,
      "gateBypassed": false,
      "timestampMs": Int64(Date().timeIntervalSince1970 * 1000),
    ]
    pendingActionEvent = payload
    saveSnapshot(hint: hint)
    emitEvent(payload)
  }

  private func openAppSettings() -> Bool {
    guard let url = URL(string: UIApplication.openSettingsURLString) else {
      return false
    }
    DispatchQueue.main.async {
      UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
    return true
  }

  private func saveSnapshot(
    keyLabel: String? = nil,
    isGreen: Bool? = nil,
    listenLabel: String? = nil,
    recordLabel: String? = nil,
    hint: String
  ) {
    if let keyLabel = keyLabel {
      sharedDefaults.set(keyLabel, forKey: Self.keyLabelStorageKey)
    }
    if let isGreen = isGreen {
      sharedDefaults.set(isGreen, forKey: Self.keyIsGreenStorageKey)
    }
    if let listenLabel = listenLabel {
      sharedDefaults.set(listenLabel, forKey: Self.listenLabelStorageKey)
    }
    if let recordLabel = recordLabel {
      sharedDefaults.set(recordLabel, forKey: Self.recordLabelStorageKey)
    }
    sharedDefaults.set(hint, forKey: Self.lastHintStorageKey)
    reloadWidgetSurfaces()
  }

  private func reloadWidgetSurfaces() {
    #if canImport(WidgetKit)
    if #available(iOS 14.0, *) {
      WidgetCenter.shared.reloadAllTimelines()
    }
    if #available(iOS 18.0, *) {
      ControlCenter.shared.reloadAllControls()
    }
    #endif
  }

  private func emitFeedback(action: String, ok: Bool, message: String) {
    emitEvent([
      "event": "action_feedback",
      "action": action,
      "ok": ok,
      "message": message,
      "timestampMs": Int64(Date().timeIntervalSince1970 * 1000),
    ])
  }

  private func emitEvent(_ payload: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      self?.eventSink?(payload)
    }
  }
}

extension AppDelegate: FlutterStreamHandler {
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    if let pending = pendingActionEvent {
      events(pending)
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }
}
