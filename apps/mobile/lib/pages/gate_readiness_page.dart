import 'package:material_ui/material_ui.dart';

import '../bridge/generated/gate.dart';
import '../design/soundtitle_tokens.dart';

/// Read-only Gate readiness snapshot. It never authorizes an operation.
class GateReadinessPage extends StatelessWidget {
  const GateReadinessPage({super.key, this.readiness});

  final GateReadiness? readiness;

  @override
  Widget build(BuildContext context) {
    final data = readiness;
    final connected = data != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Gate 就绪状态', style: StType.title)),
      body: ListView(
        padding: const EdgeInsets.all(StSpace.lg),
        children: [
          Text('Gate 就绪状态', style: StType.display),
          const SizedBox(height: StSpace.sm),
          Text(
            '只读快照，不代表授权；授权仍需要 Gate challenge、可信声纹和语义核验。',
            style: StType.body.copyWith(color: StColors.mutedForeground),
          ),
          const SizedBox(height: StSpace.lg),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(StSpace.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.shield_outlined, color: StColors.accent),
                      const SizedBox(width: StSpace.sm),
                      const Expanded(
                        child: Text('只读 readiness', style: StType.label),
                      ),
                      Text(
                        connected ? '已读取' : '未接入',
                        style: StType.caption.copyWith(
                          color: connected ? StColors.accent : StColors.warning,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: StSpace.sm),
                  const Divider(color: StColors.divider),
                  _ReadyRow(label: 'MCP / IPC 通道', value: data?.transportReady),
                  _ReadyRow(label: '可信音频采集', value: data?.captureReady),
                  _ReadyRow(
                    label: '待验证 Challenge',
                    value: data?.activeChallenges,
                  ),
                  _ReadyRow(label: '活动 Token', value: data?.activeTokens),
                  _ReadyRow(
                    label: '低风险 denoise',
                    value: data?.lowRiskDenoiseAllowed,
                  ),
                  _ReadyRow(
                    label: '绿钥匙操作',
                    value: data?.greenOperationsAllowed,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: StSpace.md),
          const Card(
            child: ListTile(
              leading: Icon(Icons.lock_outline, color: StColors.warning),
              title: Text('生产授权入口关闭'),
              subtitle: Text('readiness 为 false 或未接入时，不能申请 Challenge。'),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReadyRow extends StatelessWidget {
  const _ReadyRow({required this.label, required this.value});

  final String label;
  final Object? value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: StSpace.xs),
    child: Row(
      children: [
        Expanded(child: Text(label, style: StType.body)),
        Text(
          value == null ? '未接入' : '$value',
          style: StType.mono.copyWith(
            color: value == null
                ? StColors.warning
                : value == true
                ? StColors.greenKey
                : StColors.mutedForeground,
          ),
        ),
      ],
    ),
  );
}
