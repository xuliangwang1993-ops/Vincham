import 'package:material_ui/material_ui.dart';

import '../bridge/generated/key_state.dart';
import '../design/soundtitle_tokens.dart';
import '../components/st_meter.dart';
import '../util/soundtitle_format.dart';

class EnrollPage extends StatelessWidget {
  const EnrollPage({
    super.key,
    required this.round,
    this.coreReady = false,
    this.auditValid = false,
    this.keyState = KeyState.redDayOne,
    this.requiredRounds = 5,
  });

  final int round;
  final bool coreReady;
  final bool auditValid;
  final KeyState keyState;
  final int requiredRounds;

  String get _keyLabel => keyStateLabel(
    keyState,
    isGreen: keyState == KeyState.greenActive,
    coreReady: coreReady,
    variant: KeyLabelVariant.gate,
  );

  Color get _keyColor => switch (keyState) {
    KeyState.greenActive => StColors.greenKey,
    KeyState.redDayOne => StColors.redKey,
    KeyState.suspended => StColors.warning,
    KeyState.revoked || KeyState.unregistered => StColors.mutedForeground,
  };

  List<String> get _reasons => [
    if (keyState != KeyState.redDayOne) '当前不是红钥匙，不能注册',
    if (!coreReady) 'Rust Core 未初始化' else if (!auditValid) '审计链校验失败',
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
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
                Text('第 $round / $requiredRounds 轮', style: StType.title),
                const SizedBox(height: StSpace.md),
                StMeter(value: round / requiredRounds, label: '注册进度'),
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
                const SizedBox(height: StSpace.lg),
                const Icon(
                  Icons.mic_none_rounded,
                  size: 40,
                  color: StColors.mutedForeground,
                ),
                const SizedBox(height: StSpace.md),
                const Text('可信采集未接通', style: StType.title),
                const SizedBox(height: StSpace.sm),
                Text(
                  '系统不会把客户端提交的布尔值或模拟向量视为声纹证明。',
                  style: StType.body.copyWith(color: StColors.mutedForeground),
                ),
                const SizedBox(height: StSpace.lg),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.lock_outline),
                    label: const Text('等待可信音频桥接'),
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
