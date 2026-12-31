import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../components/st_card.dart';
import '../design/soundtitle_tokens.dart';
import '../port/incoming_verification.dart';
import '../port/port_backend_client.dart';
import '../port/port_native_channels.dart';
import '../port/port_session_store.dart';

/// Unified Vincham Port verify & fill-back screen.
/// Every incoming 2FA source (SMS deep link, OCR, voice readout, email,
/// one-time link, TOTP, reminder-only) lands here, verifies with STT +
/// SpeechBrain voiceprint (+ step-up on behavioural drift), fills the code
/// to clipboard, and jumps back to [ReturnTarget].
class PortVerifyPage extends StatefulWidget {
  const PortVerifyPage({
    super.key,
    required this.incoming,
    this.backendClient,
    this.autoStartRecording = true,
    this.deviceId = 'vincham-mobile-device',
    this.onOpenReturnUrl,
  });

  final IncomingVerification incoming;
  final PortBackendClient? backendClient;
  final bool autoStartRecording;
  final String deviceId;
  final Future<bool> Function(String url)? onOpenReturnUrl;

  @override
  State<PortVerifyPage> createState() => _PortVerifyPageState();
}

class _PortVerifyPageState extends State<PortVerifyPage> {
  late final PortBackendClient _client;
  late final TextEditingController _codeController;
  late final TextEditingController _passcodeController;
  late final FocusNode _codeFocusNode;
  late DateTime _openedAt;

  ReturnTarget? _returnTarget;
  bool _recording = false;
  bool _submitting = false;
  bool _loggingIn = false;
  String _statusMessage = '';
  PortVerifyResult? _lastResult;
  PortStepUpChallenge? _activeStepUp;
  bool _stepUpConfirmed = false;
  int? _timeToStartMs;

  @override
  void initState() {
    super.initState();
    _client = widget.backendClient ?? PortBackendClient();
    _codeController = TextEditingController(
      text: widget.incoming.extractedCode.isNotEmpty
          ? widget.incoming.extractedCode
          : widget.incoming.oneTimeLink,
    );
    _passcodeController = TextEditingController();
    _codeFocusNode = FocusNode();
    _returnTarget = widget.incoming.returnTarget;
    _openedAt = DateTime.now();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!widget.incoming.source.isReminderOnly) {
        _codeFocusNode.requestFocus();
        if (widget.autoStartRecording) {
          _startRecording();
        }
      }
    });
  }

  @override
  void dispose() {
    _codeController.dispose();
    _passcodeController.dispose();
    _codeFocusNode.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    final pass = _passcodeController.text.trim();
    if (pass.isEmpty) {
      setState(() => _statusMessage = '请输入 Vincham Port 访问口令');
      return;
    }
    setState(() {
      _loggingIn = true;
      _statusMessage = '正在登录 Port 后端...';
    });
    try {
      final res = await _client.login(pass);
      if (res.ok && res.sessionToken.isNotEmpty) {
        // Share the session with the gate voice lock (voiceprint check,
        // Windows speech-to-text).
        unawaited(PortSessionStore.instance.remember(res.sessionToken));
      }
      if (!mounted) return;
      setState(() {
        _loggingIn = false;
        _statusMessage = res.message;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _loggingIn = false;
        _statusMessage = '登录异常: $e';
      });
    }
  }

  Future<void> _startRecording() async {
    if (_recording || _submitting) return;
    final res = await PortNativeChannels.startWavRecording();
    if (!mounted) return;
    setState(() {
      _recording = res.ok;
      _timeToStartMs = DateTime.now().difference(_openedAt).inMilliseconds;
      _statusMessage = res.ok
          ? (_activeStepUp != null
                ? '正在录音：请清晰朗读升级挑战码 ${_activeStepUp!.challengeCode}（至少 3 秒）'
                : '麦克风已开启：请放慢语速朗读验证码（至少 3 秒）')
          : res.message;
    });
  }

  Future<void> _stopAndVerify() async {
    if (!_recording || _submitting) return;
    setState(() {
      _submitting = true;
      _statusMessage = '正在停止录音并上传核验（STT + 声纹 + 行为风控）...';
    });
    final rec = await PortNativeChannels.stopWavRecording();
    if (!mounted) return;
    setState(() => _recording = false);

    if (!rec.ok || rec.bytes.isEmpty) {
      setState(() {
        _submitting = false;
        _statusMessage = rec.message;
      });
      return;
    }

    if (!_client.isAuthenticated) {
      setState(() {
        _submitting = false;
        _statusMessage = '尚未登录 Port 后端，请先在上方输入访问口令登录后重试。';
      });
      return;
    }

    try {
      final coarseLoc = await PortNativeChannels.getCoarseLocation();
      final signals = BehaviouralSignalsPayload(
        deviceId: widget.deviceId,
        coarseLocation: coarseLoc,
        localHour: DateTime.now().hour,
        timeToStartMs: _timeToStartMs,
      );

      final result = await _client.verifyIncoming(
        audioBytes: rec.bytes,
        expectedCode: _codeController.text.trim(),
        source: widget.incoming.source,
        sourceApp: widget.incoming.sourceApp,
        returnUrl: _returnTarget?.launchUrl ?? '',
        signals: signals,
        stepupId: _activeStepUp?.stepupId,
        stepupConfirmed: _stepUpConfirmed,
      );
      if (!mounted) return;

      if (result.stepupRequired && result.stepup != null) {
        setState(() {
          _submitting = false;
          _lastResult = result;
          _activeStepUp = result.stepup;
          _stepUpConfirmed = false;
          _statusMessage =
              '检测到行为漂移（评分 ${result.drift?.driftScore ?? 0}），请完成升级验证：勾选确认并朗读新挑战码 ${result.stepup!.challengeCode}。';
        });
        return;
      }

      setState(() {
        _submitting = false;
        _lastResult = result;
        if (result.unlocked) {
          _activeStepUp = null;
          _statusMessage = '核验通过！已复制验证码到剪贴板。';
        } else {
          _statusMessage =
              '核验未通过：${result.codeOk ? result.voiceprintReason : result.codeReason}';
        }
      });

      if (result.unlocked) {
        await _fillAndReturn(
          result.verifiedCode.isNotEmpty
              ? result.verifiedCode
              : _codeController.text.trim(),
        );
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _statusMessage = '核验请求失败: $e';
      });
    }
  }

  Future<void> _fillAndReturn(String payload) async {
    if (payload.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: payload));
    }
    if (!mounted) return;
    final url = _returnTarget?.launchUrl ?? '';
    if (url.isNotEmpty) {
      final launcher =
          widget.onOpenReturnUrl ?? PortNativeChannels.openReturnUrl;
      final launched = await launcher(url);
      if (!mounted) return;
      setState(() {
        _statusMessage = launched
            ? '已复制到剪贴板并跳回 ${_returnTarget!.appName}（iOS 系统限制无法替您键入其他应用，请直接粘贴或点键盘上方自动填充）。'
            : '已复制到剪贴板，但无法自动唤起 ${_returnTarget!.appName}，请手动切回并粘贴。';
      });
    } else {
      setState(() {
        _statusMessage = '已复制到剪贴板，请切回原应用直接粘贴。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isReminder = widget.incoming.source.isReminderOnly;
    final isLink =
        widget.incoming.source == IncomingVerificationSource.oneTimeLink;

    return Scaffold(
      body: ListView(
        padding: const EdgeInsets.fromLTRB(StSpace.page, 10, StSpace.page, 28),
        children: [
          const Text('Port 统一核验与回填', style: StType.display),
          const SizedBox(height: 6),
          const Text('短信、邮件与一次性链接核验', style: StType.subtitle),
          const SizedBox(height: 18),
          StCard(
            child: Padding(
              padding: const EdgeInsets.all(StSpace.cardPad),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.verified_user_outlined,
                        color: StColors.accent,
                      ),
                      const SizedBox(width: StSpace.sm),
                      Expanded(
                        child: Text(
                          widget.incoming.source.displayName,
                          style: StType.title,
                        ),
                      ),
                    ],
                  ),
                  if (widget.incoming.sourceApp.isNotEmpty) ...[
                    const SizedBox(height: StSpace.xs),
                    Text(
                      '来源应用：${widget.incoming.sourceApp}',
                      style: StType.caption,
                    ),
                  ],
                  if (widget.incoming.note.isNotEmpty) ...[
                    const SizedBox(height: StSpace.xs),
                    Text(widget.incoming.note, style: StType.body),
                  ],
                  if (widget.incoming.rawText.isNotEmpty) ...[
                    const SizedBox(height: StSpace.sm),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(StSpace.sm),
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        widget.incoming.rawText,
                        style: StType.caption,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: StSpace.md),
          // Return target selector (closes the loop back to the originating app)
          StCard(
            child: Padding(
              padding: const EdgeInsets.all(StSpace.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('核验通过后返回应用', style: StType.title),
                  const SizedBox(height: StSpace.xs),
                  DropdownButtonFormField<ReturnTarget>(
                    initialValue:
                        KnownReturnTargets.defaults.contains(_returnTarget)
                        ? _returnTarget
                        : null,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      hintText: '选择要跳回的原应用（可选）',
                    ),
                    items: KnownReturnTargets.defaults
                        .map(
                          (t) => DropdownMenuItem<ReturnTarget>(
                            value: t,
                            child: Text(t.appName),
                          ),
                        )
                        .toList(),
                    onChanged: (val) => setState(() => _returnTarget = val),
                  ),
                  if (_returnTarget != null && _returnTarget!.canLaunch) ...[
                    const SizedBox(height: StSpace.xs),
                    Text(
                      '返回目标：${_returnTarget!.appName} (${_returnTarget!.launchUrl})',
                      style: StType.caption,
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: StSpace.md),
          if (isReminder)
            StCard(
              child: Padding(
                padding: const EdgeInsets.all(StSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('应用端内协助模式', style: StType.title),
                    const SizedBox(height: StSpace.sm),
                    Text(
                      '此类验证（推送确认、数字匹配、Passkey、YubiKey 或银行端内认证）允许原应用自行完成，Port 不强行接管，只在旁协助并帮您一键返回。',
                      style: StType.body,
                    ),
                    if (_codeController.text.isNotEmpty) ...[
                      const SizedBox(height: StSpace.sm),
                      Text(
                        '参考数字/提示：${_codeController.text}',
                        style: StType.display,
                      ),
                    ],
                    const SizedBox(height: StSpace.md),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: () =>
                            _fillAndReturn(_codeController.text.trim()),
                        icon: const Icon(Icons.reply_rounded),
                        label: Text(
                          _returnTarget != null
                              ? '已完成，返回 ${_returnTarget!.appName}'
                              : '复制提示并返回原应用',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            if (!_client.isAuthenticated)
              StCard(
                child: Padding(
                  padding: const EdgeInsets.all(StSpace.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('连接 Port 核验后端', style: StType.title),
                      const SizedBox(height: StSpace.xs),
                      Text(
                        '首次使用请输入您的 Port 访问口令以获取短期签名会话（应用不保存主口令）。',
                        style: StType.caption,
                      ),
                      const SizedBox(height: StSpace.sm),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _passcodeController,
                              obscureText: true,
                              decoration: const InputDecoration(
                                border: OutlineInputBorder(),
                                hintText: '输入 Port 访问口令',
                              ),
                            ),
                          ),
                          const SizedBox(width: StSpace.sm),
                          FilledButton(
                            onPressed: _loggingIn ? null : _login,
                            child: Text(_loggingIn ? '登录中...' : '登录'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: StSpace.md),
            StCard(
              child: Padding(
                padding: const EdgeInsets.all(StSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isLink ? '待核验的一次性登录链接' : '待朗读核验的验证码',
                      style: StType.title,
                    ),
                    const SizedBox(height: StSpace.xs),
                    Text(
                      isLink
                          ? '通过声纹核验后才会复制或打开此一次性链接。'
                          : '输入框已自动聚焦弹出键盘；如快捷指令未带入短信内容，可直接点键盘上方系统短信验证码自动填入。',
                      style: StType.caption,
                    ),
                    const SizedBox(height: StSpace.sm),
                    TextField(
                      key: const Key('port_verify_code_field'),
                      controller: _codeController,
                      focusNode: _codeFocusNode,
                      autofocus: true,
                      autofillHints: isLink
                          ? const [AutofillHints.url]
                          : const [AutofillHints.oneTimeCode],
                      keyboardType: isLink
                          ? TextInputType.url
                          : TextInputType.number,
                      style: isLink ? StType.body : StType.display,
                      decoration: InputDecoration(
                        border: const OutlineInputBorder(),
                        hintText: isLink ? 'https://...' : '输入或等待自动解析 6 位验证码',
                      ),
                    ),
                    if (_activeStepUp != null) ...[
                      const SizedBox(height: StSpace.md),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(StSpace.sm),
                        decoration: BoxDecoration(
                          border: Border.all(color: StColors.warning),
                          borderRadius: BorderRadius.circular(StRadius.sm),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('升级验证（检测到行为漂移）', style: StType.title),
                            const SizedBox(height: StSpace.xs),
                            Text(
                              '请清晰朗读新的 6 位挑战码：${_activeStepUp!.challengeCode}',
                              style: StType.display,
                            ),
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              value: _stepUpConfirmed,
                              onChanged: (v) =>
                                  setState(() => _stepUpConfirmed = v == true),
                              title: const Text('我明确确认这是本人本次主动发起的验证操作'),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: StSpace.md),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _submitting
                                ? null
                                : (_recording
                                      ? _stopAndVerify
                                      : _startRecording),
                            icon: Icon(
                              _recording
                                  ? Icons.stop_circle_outlined
                                  : Icons.mic_rounded,
                            ),
                            label: Text(
                              _submitting
                                  ? '正在核验...'
                                  : (_recording ? '说完并提交核验' : '开始录音朗读'),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_statusMessage.isNotEmpty) ...[
                      const SizedBox(height: StSpace.sm),
                      Text(_statusMessage, style: StType.body),
                    ],
                    if (_lastResult != null) ...[
                      const SizedBox(height: StSpace.sm),
                      Text(
                        '识别文本：${_lastResult!.sttText.isEmpty ? "无" : _lastResult!.sttText}  |  '
                        '声纹：${_lastResult!.voiceprintScore?.toStringAsFixed(1) ?? "-"}  |  '
                        '防伪(PAD)：${_lastResult!.padResult}  |  '
                        '审计链 #${_lastResult!.auditSeq}',
                        style: StType.caption,
                      ),
                      if (_lastResult!.unlocked) ...[
                        const SizedBox(height: StSpace.sm),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: () => _fillAndReturn(
                              _lastResult!.verifiedCode.isNotEmpty
                                  ? _lastResult!.verifiedCode
                                  : _codeController.text.trim(),
                            ),
                            icon: const Icon(Icons.open_in_new_rounded),
                            label: Text(
                              _returnTarget != null
                                  ? '复制并返回 ${_returnTarget!.appName}'
                                  : '再次复制验证码',
                            ),
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
