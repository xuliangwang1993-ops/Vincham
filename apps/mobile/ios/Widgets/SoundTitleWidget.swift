import Foundation
#if canImport(SwiftUI) && canImport(WidgetKit)
import SwiftUI
import WidgetKit

enum SoundTitleWidgetStorage {
  static let appGroupSuite = "group.com.soundtitle.soundtitle"
  static let keyLabelStorageKey = "soundtitle.key_color_label"
  static let keyIsGreenStorageKey = "soundtitle.key_is_green"
  static let listenLabelStorageKey = "soundtitle.listen_label"
  static let recordLabelStorageKey = "soundtitle.record_label"
  static let lastHintStorageKey = "soundtitle.last_hint"
  static let defaultHint = "操作将由主应用进行权限与 Gate 校验"

  static func loadEntry(at date: Date = Date()) -> SoundTitleWidgetEntry {
    let defaults = UserDefaults(suiteName: appGroupSuite) ?? .standard
    return SoundTitleWidgetEntry(
      date: date,
      keyLabel: defaults.string(forKey: keyLabelStorageKey) ?? "红钥匙",
      isGreen: defaults.bool(forKey: keyIsGreenStorageKey),
      listenLabel: defaults.string(forKey: listenLabelStorageKey) ?? "监听关闭",
      recordLabel: defaults.string(forKey: recordLabelStorageKey) ?? "未在录音",
      lastHint: defaults.string(forKey: lastHintStorageKey) ?? defaultHint
    )
  }
}

struct SoundTitleWidgetEntry: TimelineEntry {
  let date: Date
  let keyLabel: String
  let isGreen: Bool
  let listenLabel: String
  let recordLabel: String
  let lastHint: String
}

struct SoundTitleWidgetProvider: TimelineProvider {
  func placeholder(in context: Context) -> SoundTitleWidgetEntry {
    SoundTitleWidgetEntry(
      date: Date(),
      keyLabel: "红钥匙",
      isGreen: false,
      listenLabel: "监听关闭",
      recordLabel: "未在录音",
      lastHint: SoundTitleWidgetStorage.defaultHint
    )
  }

  func getSnapshot(in context: Context, completion: @escaping (SoundTitleWidgetEntry) -> Void) {
    completion(SoundTitleWidgetStorage.loadEntry())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<SoundTitleWidgetEntry>) -> Void) {
    let entry = SoundTitleWidgetStorage.loadEntry()
    let refreshDate = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
    completion(Timeline(entries: [entry], policy: .after(refreshDate)))
  }
}

private enum SoundTitleWidgetPalette {
  static let background = Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0)
  static let card = Color(red: 25.0 / 255.0, green: 33.0 / 255.0, blue: 52.0 / 255.0)
  static let primary = Color(red: 30.0 / 255.0, green: 58.0 / 255.0, blue: 95.0 / 255.0)
  static let foreground = Color.white
  static let mutedForeground = Color(red: 148.0 / 255.0, green: 163.0 / 255.0, blue: 184.0 / 255.0)
  static let redKey = Color(red: 220.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0)
  static let greenKey = Color(red: 16.0 / 255.0, green: 185.0 / 255.0, blue: 129.0 / 255.0)
}

private func soundTitleActionURL(action: String) -> URL? {
  var components = URLComponents()
  components.scheme = "soundtitle"
  components.host = "action"
  components.path = "/\(action)"
  components.queryItems = [URLQueryItem(name: "source", value: "widget")]
  return components.url
}

struct SoundTitleWidgetEntryView: View {
  @Environment(\.widgetFamily) private var family
  let entry: SoundTitleWidgetEntry

  private var keyTone: Color {
    entry.isGreen ? SoundTitleWidgetPalette.greenKey : SoundTitleWidgetPalette.redKey
  }

  @ViewBuilder
  var body: some View {
    if #available(iOS 16.0, *) {
      switch family {
      case .systemSmall:
        smallView
      case .systemMedium:
        mediumView
      case .accessoryCircular:
        lockCircularView
      case .accessoryRectangular:
        lockRectangularView
      case .accessoryInline:
        lockInlineView
      default:
        smallView
      }
    } else {
      switch family {
      case .systemMedium:
        mediumView
      default:
        smallView
      }
    }
  }

  private var smallView: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("SoundTitle")
          .font(.caption.weight(.bold))
          .foregroundColor(SoundTitleWidgetPalette.foreground)
        Spacer()
        Text(entry.keyLabel)
          .font(.caption2.weight(.bold))
          .foregroundColor(keyTone)
      }
      Text("\(entry.listenLabel) · \(entry.recordLabel)")
        .font(.subheadline.weight(.semibold))
        .foregroundColor(SoundTitleWidgetPalette.foreground)
        .lineLimit(1)
      Text(entry.lastHint)
        .font(.caption2)
        .foregroundColor(SoundTitleWidgetPalette.mutedForeground)
        .lineLimit(2)
      if let url = soundTitleActionURL(action: "lock_status") {
        Link(destination: url) {
          Text("查看锁状态")
            .font(.caption2.weight(.semibold))
            .foregroundColor(SoundTitleWidgetPalette.foreground)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(SoundTitleWidgetPalette.primary)
            .cornerRadius(8)
        }
      }
    }
    .padding(12)
    .background(SoundTitleWidgetPalette.card)
  }

  private var mediumView: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label("SoundTitle", systemImage: "lock.shield")
          .font(.subheadline.weight(.bold))
          .foregroundColor(SoundTitleWidgetPalette.foreground)
        Spacer()
        Text(entry.keyLabel)
          .font(.caption.weight(.bold))
          .foregroundColor(keyTone)
      }
      Text("\(entry.listenLabel) · \(entry.recordLabel)")
        .font(.footnote.weight(.semibold))
        .foregroundColor(SoundTitleWidgetPalette.foreground)
        .lineLimit(1)
      Text(entry.lastHint)
        .font(.caption2)
        .foregroundColor(SoundTitleWidgetPalette.mutedForeground)
        .lineLimit(1)
      HStack(spacing: 8) {
        actionLink(title: "监听", action: "listen")
        actionLink(title: "录音", action: "record")
        actionLink(title: "锁状态", action: "lock_status")
      }
    }
    .padding(12)
    .background(SoundTitleWidgetPalette.card)
  }

  private func actionLink(title: String, action: String) -> some View {
    Group {
      if let url = soundTitleActionURL(action: action) {
        Link(destination: url) {
          Text(title)
            .font(.caption.weight(.semibold))
            .foregroundColor(SoundTitleWidgetPalette.foreground)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(SoundTitleWidgetPalette.primary)
            .cornerRadius(8)
        }
      }
    }
  }

  private var lockCircularView: some View {
    ZStack {
      Image(systemName: entry.isGreen ? "lock.open.fill" : "lock.fill")
        .font(.system(size: 18, weight: .bold))
    }
    .widgetURL(soundTitleActionURL(action: "lock_status"))
  }

  private var lockRectangularView: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text("SoundTitle · \(entry.keyLabel)")
        .font(.caption.weight(.bold))
        .lineLimit(1)
      Text("\(entry.listenLabel) · \(entry.recordLabel)")
        .font(.caption2)
        .lineLimit(1)
      Text(entry.lastHint)
        .font(.caption2)
        .lineLimit(1)
    }
    .widgetURL(soundTitleActionURL(action: "lock_status"))
  }

  private var lockInlineView: some View {
    Text("SoundTitle · \(entry.keyLabel) · \(entry.listenLabel)")
      .widgetURL(soundTitleActionURL(action: "lock_status"))
  }
}

/// Entry point of the SoundTitleWidgetExtension target.
/// App Intents / ControlWidget live in the Runner app target instead.
@main
struct SoundTitleWidget: Widget {
  let kind: String = "SoundTitleWidget"

  private var supportedWidgetFamilies: [WidgetFamily] {
    if #available(iOS 16.0, *) {
      return [
        .systemSmall,
        .systemMedium,
        .accessoryCircular,
        .accessoryRectangular,
        .accessoryInline,
      ]
    } else {
      return [.systemSmall, .systemMedium]
    }
  }

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: SoundTitleWidgetProvider()) { entry in
      SoundTitleWidgetEntryView(entry: entry)
    }
    .configurationDisplayName("SoundTitle 声纹锁")
    .description("查看钥匙状态并向主应用发起监听、录音或锁状态校验请求。")
    .supportedFamilies(supportedWidgetFamilies)
  }
}
#endif
