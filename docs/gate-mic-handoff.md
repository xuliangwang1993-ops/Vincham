# Gate 麦克风交接规范（agent → 声纹锁 → agent）

## 适用范围

只适用于**安装了 SoundTitle Gate 的 agent**。agent 在屏幕上运行、产生需要认证的
需求（要填验证码 / 密码 / 二次验证码）时，必须遵守本规范。不是 agent 触发的认证
（系统页面、其他 App、普通网站）不要求走这套流程。

## 归还规则（单一取麦者 = 直接还；多 agent 才涉及分配）

- 后台**只有一个**取麦者（交麦的那个 agent）：认证完成后，麦克风**直接还给它**。
  这时不存在「分配给谁」的问题。
- 后台**有多个** agent 时：才需要声纹锁决定把麦克风交给哪一个（按用户语音指令或
  Gate 策略）；默认仍是还给取麦者。

```
agent（取麦者，屏幕前台）
   │ 1. 停掉自己的麦克风
   │ 2. 通过 Gate 通知声纹锁：「我要认证，交麦」
   ▼
声纹锁（接麦）
   │ 3. 拿麦克风，语音 → 文字（验证码 / 登录信息）
   │ 4. 把识别结果填回 agent 的认证输入框，完成认证
   │ 5. 认证完成 → 把麦克风还给取麦者 agent
   ▼
agent（取麦者）→ 取回麦克风
```

## 规则

1. **主动交麦**：agent 一旦要认证，必须先停用自己的麦克风，再通过 Gate 请求声纹锁接麦。
   不得在认证进行中继续占用麦克风。
2. **声纹锁录入**：声纹锁拿到麦克风后，把用户语音识别成文字，并回填到发起请求的 agent
   的认证输入框。
3. **还麦给取麦者**：认证完成后，麦克风**还给取麦者**。如果后台**只有一个** agent，
   直接还给它（没有「分配」问题）；如果后台**有多个** agent，才由声纹锁决定把麦克风
   交给谁（默认还取麦者，除非用户语音指定）。
4. **不在此链上的认证**：不是 agent 触发的认证（系统页面、其他 App、普通网站）
   不要求实现本流程。
5. **失败与超时**：语音识别失败、超时、用户取消时，声纹锁把麦克风还给取麦者 agent，
   并回报失败原因；agent 可重试。

## 与 Gate 协议的关系

Gate 的 `GateChallengeRequest` 已有 `agent_id`（谁）与 `transport`（Mcp / LocalIpc /
RestWebhook）。本规范要求：

- 只有带 `agent_id` 的请求可以唤起声纹锁接麦；不带 `agent_id` 的请求（非 agent 触发）
  不唤起声纹锁。
- 交麦请求建议带 `mic_handoff: true` 字段（`additionalProperties: true`，向后兼容）。
- 声纹锁把识别结果回填到 `agent_id` 对应的输入框后，按 Gate 流程完成认证并生成 token，
  再把麦克风还给 `agent_id`。

## 平台差异（实现注意）

- **Android**：可以用前台服务 + `AudioFocus` + 悬浮窗（`SYSTEM_ALERT_WINDOW`）做到
  「盖在 agent 之上、抢麦、读码、还麦」。
- **iOS**：系统不允许盖在别的 App 之上；后台录音靠 `UIBackgroundModes: audio` 保持；
  交接入口通常是通知 / Live Activity（灵动岛）提示用户点开声纹锁，由声纹锁拿麦读码。
  取麦者 agent 在 iOS 上需通过系统允许的方式（通知引用 / 同 App 内嵌 WebView）把请求交给声纹锁。

## Gate agent 的附加能力（语音驱动）

安装了 Gate 的 agent 比普通 App 多出两项能力，由 Gate 授权并通过声纹锁的语音指令触发：

1. **语音把后台 agent 拉到前台**
   - agent 在后台（未占屏）时，用户在声纹锁说出指定指令（如「把 X 拉出来」），
     Gate 将对应 agent 的界面带到前台。
   - 只对**装了 Gate 的 agent** 生效；不是 Gate agent 的东西不在这个能力里。
2. **前台麦克风传到后台**
   - 前台 agent（或声纹锁）正在占麦克风时，用户语音指令可把麦克风交到后台
     （例如「转到后台」「把麦交给 X」）：前台释放 audio session → 后台 agent
     通过 Gate 的前台服务接麦继续听。

对应 Gate 协议字段（均为 `additionalProperties: true`，向后兼容）：
- `mic_handoff: true` —— agent 承诺交麦/接麦（已有）
- `voice_control: ["raise_to_front", "handoff_to_background"]` —— agent 在 Gate 注册时声明
  它接受上述两类语音指令

Android 实现：前台服务（`FOREGROUND_SERVICE_TYPE_MICROPHONE`）+ `AudioFocus` +
语音命令识别；iOS 受系统限制（后台靠 `UIBackgroundModes: audio`，无法盖在其他 App 上）。
