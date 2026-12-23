import Foundation
#if canImport(AppIntents)
import AppIntents
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

enum SoundTitleIntentConstants {
  static let appGroupSuite = "group.com.soundtitle.soundtitle"
  static let keyLabelStorageKey = "soundtitle.key_color_label"
  static let listenLabelStorageKey = "soundtitle.listen_label"
  static let lastHintStorageKey = "soundtitle.last_hint"
  static let pendingActionStorageKey = "soundtitle.pending_action"
  static let pendingSourceStorageKey = "soundtitle.pending_source"
  static let pendingTimestampStorageKey = "soundtitle.pending_timestamp_ms"

  static let actionListen = "listen"
  static let actionRecord = "record"
  static let actionLockStatus = "lock_status"
}

/// Queues an external entry action for Flutter/Rust without bypassing the Green Key Gate.
enum SoundTitlePendingActionStore {
  static func enqueue(action: String, source: String, hint: String) {
    let defaults = UserDefaults(suiteName: SoundTitleIntentConstants.appGroupSuite) ?? .standard
    defaults.set(action, forKey: SoundTitleIntentConstants.pendingActionStorageKey)
    defaults.set(source, forKey: SoundTitleIntentConstants.pendingSourceStorageKey)
    defaults.set(
      Int64(Date().timeIntervalSince1970 * 1000),
      forKey: SoundTitleIntentConstants.pendingTimestampStorageKey
    )
    defaults.set(hint, forKey: SoundTitleIntentConstants.lastHintStorageKey)
  }

  static func readStatusSummary() -> String {
    let defaults = UserDefaults(suiteName: SoundTitleIntentConstants.appGroupSuite) ?? .standard
    let keyLabel = defaults.string(forKey: SoundTitleIntentConstants.keyLabelStorageKey) ?? "红钥匙"
    let listenLabel = defaults.string(forKey: SoundTitleIntentConstants.listenLabelStorageKey) ?? "监听关闭"
    return "\(keyLabel) · \(listenLabel)"
  }
}

#if canImport(AppIntents)
@available(iOS 16.0, *)
struct SoundTitleListenIntent: AppIntent {
  static var title: LocalizedStringResource = "请求监听"
  static var description = IntentDescription("打开 SoundTitle 并在权限与绿钥匙 Gate 校验后发起监听。")
  static var openAppWhenRun: Bool = true

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let hint = "已收到监听请求，等待权限与 Gate 校验"
    SoundTitlePendingActionStore.enqueue(
      action: SoundTitleIntentConstants.actionListen,
      source: "app_intent",
      hint: hint
    )
    return .result(dialog: IntentDialog("已向 SoundTitle 发送监听请求，等待权限与绿钥匙 Gate 校验。"))
  }
}

@available(iOS 16.0, *)
struct SoundTitleRecordIntent: AppIntent {
  static var title: LocalizedStringResource = "请求录音"
  static var description = IntentDescription("打开 SoundTitle 并在权限与绿钥匙 Gate 校验后开始主动录音。")
  static var openAppWhenRun: Bool = true

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let hint = "已收到录音请求，等待权限与 Gate 校验"
    SoundTitlePendingActionStore.enqueue(
      action: SoundTitleIntentConstants.actionRecord,
      source: "app_intent",
      hint: hint
    )
    return .result(dialog: IntentDialog("已向 SoundTitle 发送录音请求，等待权限与绿钥匙 Gate 校验。"))
  }
}

@available(iOS 16.0, *)
struct SoundTitleLockStatusIntent: AppIntent {
  static var title: LocalizedStringResource = "查看锁状态"
  static var description = IntentDescription("打开 SoundTitle 查看声纹锁与绿钥匙 Gate 状态。")
  static var openAppWhenRun: Bool = true

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let summary = SoundTitlePendingActionStore.readStatusSummary()
    SoundTitlePendingActionStore.enqueue(
      action: SoundTitleIntentConstants.actionLockStatus,
      source: "app_intent",
      hint: "正在查看声纹锁与 Gate 状态"
    )
    return .result(dialog: IntentDialog("当前状态：\(summary)，请在主应用中查看完整核验结果。"))
  }
}

/// Registers App Intents for Shortcuts, Siri, and iPhone Action Button.
@available(iOS 16.0, *)
struct SoundTitleAppShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: SoundTitleListenIntent(),
      phrases: [
        "在 \(.applicationName) 请求监听",
        "开启 \(.applicationName) 监听",
      ],
      shortTitle: "监听",
      systemImageName: "waveform"
    )
    AppShortcut(
      intent: SoundTitleRecordIntent(),
      phrases: [
        "在 \(.applicationName) 请求录音",
        "开始 \(.applicationName) 录音",
      ],
      shortTitle: "录音",
      systemImageName: "mic.circle"
    )
    AppShortcut(
      intent: SoundTitleLockStatusIntent(),
      phrases: [
        "查看 \(.applicationName) 锁状态",
        "检查 \(.applicationName) Gate 状态",
      ],
      shortTitle: "锁状态",
      systemImageName: "lock.shield"
    )
  }
}
#endif

#if canImport(WidgetKit) && canImport(SwiftUI) && canImport(AppIntents)
@available(iOS 18.0, *)
struct SoundTitleListenControl: ControlWidget {
  static let kind = "com.soundtitle.soundtitle.control.listen"

  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: Self.kind) {
      ControlWidgetButton(action: SoundTitleListenIntent()) {
        Label("监听", systemImage: "waveform")
      }
    }
    .displayName("SoundTitle 监听")
    .description("向主应用发送监听请求，不绕过绿钥匙 Gate。")
  }
}

@available(iOS 18.0, *)
struct SoundTitleRecordControl: ControlWidget {
  static let kind = "com.soundtitle.soundtitle.control.record"
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: Self.kind) {
      ControlWidgetButton(action: SoundTitleRecordIntent()) {
        Label("录音", systemImage: "mic.circle")
      }
    }
    .displayName("SoundTitle 录音")
    .description("向主应用发送主动录音请求，不绕过绿钥匙 Gate。")
  }
}

@available(iOS 18.0, *)
struct SoundTitleLockStatusControl: ControlWidget {
  static let kind = "com.soundtitle.soundtitle.control.lock_status"
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: Self.kind) {
      ControlWidgetButton(action: SoundTitleLockStatusIntent()) {
        Label("锁状态", systemImage: "lock.shield")
      }
    }
    .displayName("SoundTitle 锁状态")
    .description("打开 SoundTitle 查看钥匙与 Gate 状态。")
  }
}
#endif
