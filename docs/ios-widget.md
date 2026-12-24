# iOS Widget / ControlWidget 接线说明

## Target 结构

`apps/mobile/ios/Runner.xcodeproj/project.pbxproj` 含三个 target：

- `Runner`：主应用，`@main AppDelegate` 与 `AudioSessionAdapter.swift`、`ControlWidget.swift` 在此编译。`ControlWidget.swift` 提供 `AppShortcutsProvider`（iOS 16+）与 `ControlWidget`（iOS 18+，控制中心/锁屏/操作按钮），由主 app 的 App Intents 元数据发现，不另建 ControlWidget Extension。
- `SoundTitleWidgetExtension`：独立 WidgetKit App Extension target，编译 `SoundTitleWidget.swift`（`@main struct SoundTitleWidget: Widget`），产物 `SoundTitleWidgetExtension.appex`，通过 Runner 的 `Embed App Extensions`（PlugIns）嵌进 IPA。支持 iOS 15+ 的 `.systemSmall`/`.systemMedium` 与 iOS 16+ 的 Lock Screen accessory 系列。
- `RunnerTests`：原单元测试 target。

## App Group

主应用与 Widget Extension 共用 App Group `group.com.soundtitle.soundtitle`，与 `Runner/AppDelegate.swift`、`Widgets/SoundTitleWidget.swift`、`Shortcuts/ControlWidget.swift` 中的 `UserDefaults(suiteName:)` 一致。`Runner/Runner.entitlements` 与 `Widgets/SoundTitleWidgetExtension.entitlements` 已声明该 App Group；签名使用 Automatic，未写死 TeamID。

在 macOS/Xcode 打开工程后，需为两个 target 选择团队协作 Team，并在 Signing & Capabilities 中确认 App Group 与 Bundle ID（`com.soundtitle.soundtitle`、`com.soundtitle.soundtitle.WidgetExtension`）可用。

## 本地构建与校验命令（macOS + Xcode）

```sh
cd apps/mobile
flutter pub get
(cd ios && pod install)
(cd ios && xcodebuild -list -project Runner.xcodeproj)
(cd ios && plutil -lint Runner/Info.plist Widgets/Info.plist Runner/Runner.entitlements Widgets/SoundTitleWidgetExtension.entitlements)
flutter build ipa --release
unzip -Z1 build/ios/ipa/*.ipa | rg 'PlugIns/SoundTitleWidgetExtension.appex'
```

CI 对应 `codemagic.yaml` 的 `soundtitle-ios` workflow：`flutter build ipa --release` 保留，新增 `xcodebuild -list`、`plutil -lint`、widget target build settings 检查、IPA 内 `.appex` 存在性检查，以及 Rust `aarch64-apple-ios` 交叉编译检查（`rustup` 缺失时显式 `BLOCKED` 并失败，不静默跳过）。

## Linux 未验证项

本机无 `xcodebuild`/Swift 编译器，也未配置 Apple Rust target，因此以下项只能在 macOS CI 或本机验证：

- Swift 源码真实编译（含 iOS 18 `ControlWidget` / `StaticControlConfiguration` 与 WidgetKit API），以及控制中心控件是否被系统发现。
- 签名、App Group entitlements 在真实 TeamID 下是否通过，以及 Widget Extension 是否被系统加载。
- Rust Apple target 矩阵（`aarch64-apple-ios` 之外的 `aarch64-apple-ios-sim`、`x86_64-apple-ios`）交叉编译。
