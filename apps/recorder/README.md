# Vincham Recorder（独立录音机 App）

一款全离线的 iOS 现场监听 / 录音 App：高增益抓弱声、降噪提电平、实时离线转写、声控录音。
纯原生 Swift + UIKit，**不依赖 Xcode**，用仓库内的 `mk.py` 工具链在 iPhone 上直接编译打包。

- Bundle ID：`au.trucite.vincham`
- 最低系统：iOS 17.0
- 语言：简体中文 / 繁體中文 / English / 日本語 / 한국어

## 功能

| 能力 | 说明 |
|---|---|
| 现场监听 | `.playAndRecord` + `defaultToSpeaker`，实时外放听到麦克风拾音；插耳机自动走耳机、仍用手机内置麦拾音，避免啸叫 |
| 高增益抓弱声 | 预放大 0–42 dB，`measurement` 模式关闭系统 AGC，配合软件噪声门与上行 AGC |
| 人声频段增强 | 140 Hz 二阶高通 + 2.4 kHz 人声清晰度峰值提升（随「人声灵敏度」0–2× 调整至 0–12 dB） |
| 声控录音 | 只有检测到人声才写盘，前后留约 0.25 s 预录缓冲与 0.6 s 话尾；静默时不写 WAV、监听也静音 |
| 离线实时转写 | `SFSpeechRecognizer` 的 `requiresOnDeviceRecognition`，边录边出文字稿，本机识别不上传，文字稿随录音以侧车 JSON 保存 |
| 录音打标记 | 录音中单键打点，停止后写入元数据，录音库可查看全部标记时间点 |
| 暂停 / 继续 | 暂停期间不写盘、麦克风保持开启，继续时无需重启音频会话（不爆音、不断轨） |
| 降噪增强 | 停止后自动生成增强版：Wiener/决策导向谱增益降噪（0–36 dB）+ 门控语音提电平（−24…−8 dBFS），原声与增强版成对保留 |
| 复听倍速 | 0.75 / 1.0 / 1.25 / 1.5 / 2.0× |
| 导出 | 分享原始 WAV，或导出 AAC 96 kbps 的 M4A（体积约 1/10） |
| 外接麦克风 | USB-C / Lightning 自动优先，也可在「麦克风」页手动选择 |
| 后台录音 | `UIBackgroundModes: audio`，锁屏或切到其它 App 继续录制 |
| 文件访问 | `UIFileSharingEnabled`，WAV 可在「文件」App →「我的 iPhone」→「Vincham」看到 |

## 源码结构（`src/`）

| 文件 | 职责 |
|---|---|
| `main.swift` | `AppDelegate` / `SceneDelegate` / 四 Tab 根控制器 |
| `RecorderEngine.swift` | 音频引擎核心：会话配置、输入选择、`processTap` 两遍 DSP（滤波+VAD → 自适应 AGC+软限幅）、声控门控写盘、VAD、打标记、播放、倍速、导出 M4A |
| `LiveTranscriber.swift` | 离线实时转写（`SFSpeechRecognizer`） |
| `RecordingMeta.swift` | 侧车元数据（`*.meta.json`：文字稿 + 标记） |
| `Enhancer.swift` | `VinchamEnhancer`：自写 radix-2 FFT 的 Wiener 谱降噪 + 门控提电平 |
| `HomeViewController.swift` | 首页：品牌条、步骤条、圆形录音按钮、实时转写卡、打标记/暂停、我的录音、三个操作块 |
| `LibraryViewController.swift` | 录音库：全部录音列表、播放、菜单 |
| `MicViewController.swift` | 麦克风路由与输入选择 |
| `SettingsViewController.swift` | 设置：语言、模式、声控、实时转写、复听速度、增益/门限、降噪/提电平 |
| `Prefs.swift` | `UserDefaults` 持久化 |
| `Theme.swift` / `UIComponents.swift` / `WaveformView.swift` | 深色主题、组件库、时域波形 |
| `L10n.swift` | 5 语言文案表 |
| `Helpers.swift` | 格式化、菜单、`vOn` 闭包式 target-action（规避工具链 `UIAction` 符号缺失） |

## 构建

本项目不使用 Xcode 工程文件，直接由声明式 `project.yaml` 驱动 `mk.py`：

```sh
export IOSDEV_P12_PASS="$(cat ~/.ios-signer/keys/p12.pass)"
python3 /tmp/iosdev/scripts/mk.py apps/recorder
```

产物：`apps/recorder/build/Vincham.ipa`。

签名需要开发者 p12 与 mobileprovision（`project.yaml` 的 `sign` 段），或改成 Ad-Hoc / 你的证书。

### 工具链约束（改代码前必读）

1. **禁止使用 `UIAction`**：该 SDK 的 `libswiftUIKit` 是空的 reexport 壳，`UIAction(title:handler:)` 链接期缺符号。一律用 `vOn(control, .touchUpInside) { … }`（`Helpers.swift` 的 `ActionSink` + selector）。
2. **禁止使用 Swift 多行字符串 `"""`**：会吞换行与缩进，导致 `L10n` key 与翻译表不匹配而回退中文。用单行字符串加 `\n` 转义。
3. **滚动区内容必须绑定宽度**：`content.widthAnchor == scroll.frameLayoutGuide.widthAnchor - 36`，否则内容会被压成半屏。
4. **不引入第三方依赖**：FFT、滤波器、降噪全部自写，只链 `UIKit / AVFoundation / Foundation / Speech`。

## 权限

| Key | 用途 |
|---|---|
| `NSMicrophoneUsageDescription` | 现场监听、录音、降噪处理 |
| `NSSpeechRecognitionUsageDescription` | 离线语音识别生成文字稿 |
| `UIBackgroundModes: [audio]` | 后台持续录音 |

## 隐私

全部处理在本机完成：录音不离开设备，转写走系统离线识别，不上传任何音频或文字。

## 已知限制

- 外放监听时若不带耳机，手机内置麦会拾到外放声形成回响；纯软件 AEC 尚未实现，当前依赖耳机规避。
- 实时转写的准确度取决于系统离线识别模型与语种；`supportsOnDeviceRecognition == false` 的语种会退回在线识别。
- 超长录音（数小时）仍在单文件内，尚无自动分卷。
