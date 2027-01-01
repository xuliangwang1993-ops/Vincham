# App Store 隐私问卷填写答案（App Privacy）

## 总览
- 是否采集数据：**否**
- 是否使用追踪（Tracking）：**否**
- 是否含第三方广告/分析 SDK：**否**

## 数据类型
所有数据类型（联系信息、健康、财务、位置、敏感信息、联系人、用户内容、浏览历史、搜索历史、标识符、使用数据、诊断）一律 **Not Collected**。

## 需单独说明的三处
1. **Audio Data**：录音仅在设备本地写入 App 沙盒；不采集、不上传，除非用户主动开启 MCP 的“允许远程音频”（默认关闭，且仅同一局域网内用户自己的电脑可读取）。
2. **Speech Recognition**：使用系统 on-device 识别（`requiresOnDeviceRecognition = true`），音频不发给 Apple 或第三方。
3. **Local Network**：可选 MCP 服务，默认关闭，启动需用户手动操作，并以设备上显示的一次性 Bearer token 鉴权。

## 加密出口合规
`ITSAppUsesNonExemptEncryption = NO`（仅使用系统 HTTPS，无自研加密）。
