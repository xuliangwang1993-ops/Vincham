import 'package:material_ui/material_ui.dart';

import '../bridge/generated/gate.dart';
import '../bridge/generated/key_state.dart';
import '../components/st_meter.dart';
import '../design/soundtitle_tokens.dart';
import '../platform/trusted_capture_channel.dart';
import '../util/soundtitle_format.dart';

class EnrollPage extends StatefulWidget {
  const EnrollPage({
    super.key,
    required this.round,
    this.coreReady = false,
    this.auditValid = false,
    this.keyState = KeyState.redDayOne,
    this.requiredRounds = 5,
    this.readiness,
    this.nativeCaptureStatus,
    this.onCaptureRound,
    this.onRoundCompleted,
  });

  final int round;
  final bool coreReady;
  final bool auditValid;
  final KeyState keyState;
  final int requiredRounds;
  final GateReadiness? readiness;
  final TrustedCaptureStatus? nativeCaptureStatus;
  final Future<TrustedCaptureOutcome> Function(
    String phraseId,
    int roundNumber,
  )?
  onCaptureRound;
  final Future<void> Function()? onRoundCompleted;

  @override
  State<EnrollPage> createState() => _EnrollPageState();
}

class _EnrollPageState extends State<EnrollPage> {
  bool _capturing = false;
  String? _lastError;
  VoiceSamplePayload? _lastSample;

  String get _keyLabel => keyStateLabel(
    widget.keyState,
    isGreen: widget.keyState == KeyState.greenActive,
    coreReady: widget.coreReady,
    variant: KeyLabelVariant.gate,
  );

  Color get _keyColor => switch (widget.keyState) {
    KeyState.greenActive => StColors.greenKey,
    KeyState.redDayOne => StColors.redKey,
    KeyState.suspended => StColors.warning,
    KeyState.revoked || KeyState.unregistered => StColors.mutedForeground,
  };

  bool get _nativeBridgeReady =>
      widget.coreReady &&
      widget.auditValid &&
      widget.keyState == KeyState.redDayOne &&
      (widget.nativeCaptureStatus?.available ?? false) &&
      (widget.nativeCaptureStatus?.hasMicPermission ?? false) &&
      widget.onCaptureRound != null;

  List<String> get _reasons => [
    if (widget.keyState != KeyState.redDayOne) '当前不是红钥匙，不能注册',
    if (!widget.coreReady)
      'Rust Core 未初始化'
    else if (!widget.auditValid)
      '审计链校验失败',
    if (widget.nativeCaptureStatus != null &&
        widget.nativeCaptureStatus!.available &&
        !widget.nativeCaptureStatus!.hasMicPermission)
      '缺少麦克风权限，请先在系统设置授权',
  ];

  Future<void> _startCaptureRound() async {
    if (_capturing || !_nativeBridgeReady) return;
    final captureFn = widget.onCaptureRound;
    if (captureFn == null) return;
    setState(() {
      _capturing = true;
      _lastError = null;
    });
    try {
      const phraseId = 'soundtitle-enroll-v1';
      final outcome = await captureFn(phraseId, widget.round);
      if (!mounted) return;
      if (outcome.ok && outcome.sample != null) {
        setState(() {
          _lastSample = outcome.sample;
          _lastError = null;
        });
        await widget.onRoundCompleted?.call();
      } else {
        setState(() {
          _lastError = outcome.message;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _capturing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final canCapture = _nativeBridgeReady && !_capturing;
    return Scaffold(
      appBar: AppBar(title: const Text('声纹注册', style: StType.title)),
      body: ListView(
        padding: const EdgeInsets.all(StSpace.lg),
        children: [
          Text('五轮功能引导', style: StType.display),
          const SizedBox(height: StSpace.sm),
          Text(
            '每轮都需要真实采集、语义核验与 Echo Gate 质量检查。',
            style: StType.body.copyWith(color: StColors.mutedForeground),
          ),
          const SizedBox(height: StSpace.lg),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(StSpace.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '第 ${widget.round} / ${widget.requiredRounds} 轮',
                    style: StType.title,
                  ),
                  const SizedBox(height: StSpace.md),
                  StMeter(
                    value: widget.round / widget.requiredRounds,
                    label: '注册进度',
                  ),
                  const SizedBox(height: StSpace.lg),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '当前钥匙状态',
                              style: StType.caption.copyWith(
                                color: StColors.mutedForeground,
                              ),
                            ),
                            const SizedBox(height: StSpace.xs),
                            Text(
                              _keyLabel,
                              style: StType.title.copyWith(color: _keyColor),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (_reasons.isNotEmpty) ...[
                    const SizedBox(height: StSpace.md),
                    for (final reason in _reasons)
                      Padding(
                        padding: const EdgeInsets.only(bottom: StSpace.sm),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Padding(
                              padding: EdgeInsets.only(top: 2),
                              child: Icon(
                                Icons.info_outline,
                                size: 18,
                                color: StColors.warning,
                              ),
                            ),
                            const SizedBox(width: StSpace.sm),
                            Expanded(
                              child: Text(
                                reason,
                                style: StType.body.copyWith(
                                  color: StColors.warning,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                  if (_lastError != null) ...[
                    const SizedBox(height: StSpace.md),
                    Text(
                      _lastError!,
                      style: StType.body.copyWith(color: StColors.warning),
                    ),
                  ],
                  if (_lastSample != null) ...[
                    const SizedBox(height: StSpace.md),
                    Text(
                      '最近一轮可信样本：时长 ${_lastSample!.durationS.toStringAsFixed(2)} s · '
                      '有效语音 ${_lastSample!.voicedS.toStringAsFixed(2)} s · '
                      'SNR ${_lastSample!.snrDb.toStringAsFixed(1)} dB · '
                      '${_lastSample!.originalSampleRateHz} Hz / ${_lastSample!.quantizationBits}-bit · '
                      'VAD ${_lastSample!.vadResult.passed ? "通过" : "未通过"}',
                      style: StType.caption.copyWith(
                        color: StColors.mutedForeground,
                      ),
                    ),
                  ],
                  const SizedBox(height: StSpace.lg),
                  Icon(
                    _nativeBridgeReady
                        ? Icons.mic_rounded
                        : Icons.mic_none_rounded,
                    size: 40,
                    color: _nativeBridgeReady
                        ? StColors.greenKey
                        : StColors.mutedForeground,
                  ),
                  const SizedBox(height: StSpace.md),
                  Text(
                    _nativeBridgeReady ? '原生可信采集已就绪' : '可信采集未接通',
                    style: StType.title,
                  ),
                  const SizedBox(height: StSpace.sm),
                  Text(
                    _nativeBridgeReady
                        ? '采集将通过原生 48 kHz PCM16LE 管线直连 Rust Echo Gate，不经过 UI 伪造。'
                        : '系统不会把客户端提交的布尔值或模拟向量视为声纹证明。',
                    style: StType.body.copyWith(
                      color: StColors.mutedForeground,
                    ),
                  ),
                  const SizedBox(height: StSpace.lg),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: FilledButton.icon(
                      onPressed: canCapture ? _startCaptureRound : null,
                      icon: Icon(
                        _nativeBridgeReady
                            ? Icons.graphic_eq_rounded
                            : Icons.lock_outline,
                      ),
                      label: Text(
                        _capturing
                            ? '正在通过可信桥采集…'
                            : _nativeBridgeReady
                            ? '开始第 ${widget.round} 轮可信采集'
                            : '等待可信音频桥接',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
