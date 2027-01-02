# App Store 提交材料 / Store listing

Bundle ID `au.trucite.vincham` · 版本 1.0 (build 1) · 最低 iOS 17.0

---

## 中文（简体）

### 名称
Vincham 录音机

### 副标题（30 字以内）
高增益抓弱声 · 离线转写 · 可远程控制

### 推广文本（170 字以内，可随时改）
把手机变成一台专业现场录音机。高增益拾音抓住远处的人声，自研降噪让嘈杂环境里的对话变清楚，离线语音识别边录边出文字稿。录音不离开设备，也能开放给自己电脑上的模型远程控制。

### 描述

**听清远处的声音**

预放大最高 42 dB，关闭系统自动增益，配合人声频段增强，把三米外的对话拉到你面前。插上耳机即可实时监听，不带回响。

**嘈杂环境也能听清**

停止录音后自动生成降噪版：自研 FFT 谱减降噪（0–36 dB）加语音提电平。原声与增强版成对保留，随时对比。

**边录边出文字稿**

系统离线语音识别，识别在本机完成，不上传。文字稿与标记随录音保存，可复制、可导出。

**只有人说话才录**

声控录音：检测到人声才写盘，前置预录缓冲不吞字，话尾自动留 0.6 秒。无人说话时既不写文件也不外放。

**远程控制**

内置 MCP 服务，让电脑上的大模型或脚本控制这台手机：开始、停止、暂停、打标记、读电平、取文字稿。默认关闭，令牌鉴权，仅局域网。

**隐私**

录音、降噪、转写全部在本机完成，默认不收集任何数据、不上传任何内容。

### 关键词（100 字符以内，逗号分隔）
录音,监听,降噪,转写,语音识别,recorder,voice,transcribe,MCP,现场录音

### 分类
主分类：工具 · 次分类：效率

### 年龄分级
4+

### 联系信息
info@truecite.com.au

---

## English

### Name
Vincham Recorder

### Subtitle (30 chars)
High-gain field recording, offline

### Promotional text (170 chars)
Turn a phone into a field recorder. High gain pulls in distant voices, built-in denoise rescues noisy rooms, and on-device speech recognition writes the transcript as you record.

### Description

**Hear what is far away**

Up to 42 dB of pre-gain, system AGC disabled, and a voice-band emphasis stage bring a conversation three metres away up close. Plug in headphones to monitor live without feedback.

**Clear in a noisy room**

Stopping a recording produces an enhanced copy automatically: in-house FFT spectral denoise (0-36 dB) plus speech level lift. The original is kept, so the two can be compared any time.

**Transcript as you record**

On-device speech recognition. Nothing is uploaded. Transcripts and bookmarks are stored with each clip and can be copied or exported.

**Record only when someone speaks**

Voice-activated capture writes only while speech is present, with a pre-roll buffer that does not clip the first syllable and a 0.6 s tail. Silence is neither written nor monitored.

**Remote control**

A built-in MCP server lets a model or script on your computer drive this phone: start, stop, pause, mark, read the level, fetch transcripts. Off by default, token-authenticated, local network only.

**Privacy**

Recording, denoising and transcription all run on this device. Nothing is collected and nothing is uploaded by default.

### Keywords (100 chars)
recorder,voice,memo,transcribe,speech,denoise,monitor,field,MCP,audio

### Category
Primary: Utilities · Secondary: Productivity

### Age rating
4+

---

## 截图规格

需要 6.9 英寸与 6.5 英寸各一组，每组 3–10 张：

| 尺寸 | 分辨率 | 用途 |
|---|---|---|
| 6.9" | 1320 × 2868 | iPhone 16 Pro Max |
| 6.5" | 1284 × 2778 | iPhone 16 Plus |

本机 1260 × 2736 的截图可直接上传到 6.5" 槽位；6.9" 槽位若缺，App Store Connect 会自动放行（同一组缩放）。建议顺序：

1. 首页 + 大录音按钮
2. 频谱与时域波形
3. 降噪前后对比
4. 文字稿
5. 设置里的远程控制面板
6. 声控录音说明

---

## 审核备注（App Review Notes）

写给审核员，减少来回：

```
This app records audio and, optionally, lets a computer on the same
local network control it.

1. Microphone: used for recording and for live monitoring to the speaker.
2. Speech recognition: on-device only (requiresOnDeviceRecognition). No
   audio is sent to Apple or any third party for transcription.
3. Local Network: the optional MCP server listens on the LAN so the user's
   own computer or script can control the recorder. NSLocalNetworkUsage­
   Description explains this. The server is OFF by default and requires a
   bearer token shown only on the device.
4. Remote audio is separately gated and OFF by default. Enabling it is the
   only path by which recorded audio leaves the device.

No account is required. No analytics, advertising or crash SDKs. No data
is collected. Privacy policy: [URL]
```

---

## 提交前检查表

- [x] 图标 1024×1024，无透明、无圆角、无水印
- [x] 隐私清单 `PrivacyInfo.xcprivacy`
- [x] 隐私政策文案（中英）
- [x] 隐私政策托管 URL：https://levo.technology/vincham/privacy.html
- [x] 支持 URL：https://levo.technology/vincham/support.html
- [ ] 6.9"/6.5" 截图
- [x] Distribution 证书 + App Store provisioning profile（Codemagic 签名组 vincham-signing，profile `Vincham Recorder AppStore`）
- [ ] App Store Connect 应用记录 / ASC 上传（构建侧成功，上传步骤 exit 1，待查密钥与 App 记录）
