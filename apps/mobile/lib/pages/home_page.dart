import 'package:material_ui/material_ui.dart';

import '../bridge/generated/key_state.dart' as rust;
import '../components/st_key_badge.dart';
import '../components/st_meter.dart';
import '../design/soundtitle_tokens.dart';

class SoundTitleHomePage extends StatelessWidget {
  const SoundTitleHomePage({
    super.key,
    this.keyState,
    this.isGreen = false,
    required this.round,
    this.coreReady = false,
    this.enrollmentAvailable = false,
    this.auditValid = false,
    this.startupFailed = false,
    this.onSuspendKey,
    this.onRevokeKey,
    this.lifecycleBusy = false,
  });

  final rust.KeyState? keyState;
  final bool isGreen;
  final int round;
  final bool coreReady;
  final bool enrollmentAvailable;
  final bool auditValid;
  final bool startupFailed;
  final Future<void> Function()? onSuspendKey;
  final Future<void> Function()? onRevokeKey;
  final bool lifecycleBusy;

  String get _label {
    final state = keyState;
    if (state == rust.KeyState.suspended) return '已暂停';
    if (state == rust.KeyState.revoked) return '已吊销';
    if (state == rust.KeyState.unregistered) return '未登记';
    if (isGreen) return '绿钥匙';
    return coreReady ? '红钥匙 · 受限' : '未连接';
  }

  @override
  Widget build(BuildContext context) {
    final state =
        keyState ??
        (isGreen ? rust.KeyState.greenActive : rust.KeyState.redDayOne);
    final green = state == rust.KeyState.greenActive;
    final frozen =
        state == rust.KeyState.suspended || state == rust.KeyState.revoked;
    final unregistered = state == rust.KeyState.unregistered;
    final tone = green ? StColors.greenKey : StColors.redKey;
    final soft = green ? StColors.greenKeySoft : StColors.redKeySoft;
    final badgeColor = green ? KeyColorView.green : KeyColorView.red;
    final canAct =
        coreReady &&
        auditValid &&
        enrollmentAvailable &&
        !frozen &&
        !unregistered;
    final actionLabel = green ? '测试 Gate' : '继续注册';
    final meterLabel = green
        ? '注册完成'
        : frozen
        ? '钥匙状态不可操作'
        : unregistered
        ? '尚未开始注册'
        : enrollmentAvailable
        ? '注册进度 $round / 5'
        : '注册待安全密钥接入';
    final meterValue = green
        ? 1.0
        : frozen || unregistered
        ? 0.0
        : earningValue;
    final auditLabel = coreReady && auditValid
        ? 'SQLite 审计链一致'
        : startupFailed
        ? '初始化失败，无法验证审计链'
        : coreReady
        ? '审计链校验失败'
        : '审计链待验证';
    final auditSubtitle = coreReady && auditValid
        ? 'SQLite事件序列与 SHA-256 一致；外部回滚锚点未接入'
        : coreReady
        ? '未通过校验，授权保持关闭'
        : 'Rust Core 未初始化，尚无审计校验结果';
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('SoundTitle', style: StType.title),
        actions: [
          IconButton(
            tooltip: '设置',
            onPressed: () => Navigator.of(context).pushNamed('/settings'),
            icon: const Icon(Icons.tune_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(StSpace.lg),
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Flexible(child: Text('声纹语义锁', style: StType.display)),
                StKeyBadge(color: badgeColor, label: _label),
              ],
            ),
            const SizedBox(height: StSpace.xl),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(StSpace.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            color: soft,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            green
                                ? Icons.lock_open_rounded
                                : Icons.lock_outline_rounded,
                            color: tone,
                            size: 28,
                          ),
                        ),
                        const SizedBox(width: StSpace.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                green
                                    ? '绿钥匙策略已就绪'
                                    : frozen
                                    ? '当前钥匙不可授权'
                                    : coreReady
                                    ? 'Rust Core 已连接'
                                    : 'Rust Core 未初始化',
                                style: StType.title,
                              ),
                              const SizedBox(height: StSpace.xs),
                              Text(
                                green
                                    ? '高风险操作仍需真实采集与可信 Gate 令牌'
                                    : frozen
                                    ? '钥匙已暂停或吊销，授权入口保持关闭'
                                    : coreReady
                                    ? '审计记录已持久化；钥匙状态与安全密钥恢复未接通，注册与授权仍关闭'
                                    : '可信 Rust Core 尚未初始化；注册与 Gate 暂不开放',
                                style: StType.body.copyWith(
                                  color: StColors.mutedForeground,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: StSpace.lg),
                    StMeter(value: meterValue, label: meterLabel, color: tone),
                    const SizedBox(height: StSpace.lg),
                    if (!frozen && !unregistered && coreReady && auditValid)
                      Padding(
                        padding: const EdgeInsets.only(bottom: StSpace.md),
                        child: Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: lifecycleBusy
                                    ? null
                                    : onSuspendKey == null
                                    ? null
                                    : () => _confirmLifecycle(
                                        context,
                                        title: '暂停钥匙',
                                        message: '暂停后当前钥匙不能授权，也不能恢复。',
                                        actionLabel: '确认暂停',
                                        action: onSuspendKey!,
                                      ),
                                icon: const Icon(Icons.pause_circle_outline),
                                label: const Text('暂停钥匙'),
                              ),
                            ),
                            const SizedBox(width: StSpace.sm),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: lifecycleBusy
                                    ? null
                                    : onRevokeKey == null
                                    ? null
                                    : () => _confirmLifecycle(
                                        context,
                                        title: '吊销钥匙',
                                        message: '吊销是终态，当前身份不可恢复，确定继续？',
                                        actionLabel: '确认吊销',
                                        action: onRevokeKey!,
                                      ),
                                icon: const Icon(Icons.delete_forever_outlined),
                                label: const Text('吊销钥匙'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        onPressed: canAct
                            ? () =>
                                  Navigator.of(context)
                                      .pushNamed(green ? '/gate' : '/enroll')
                            : null,
                        icon: Icon(
                          green
                              ? Icons.shield_rounded
                              : Icons.arrow_forward_rounded,
                        ),
                        label: Text(actionLabel),
                        style: FilledButton.styleFrom(
                          backgroundColor: tone,
                          foregroundColor: StColors.foreground,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(StRadius.md),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: StSpace.md),
            Row(
              children: [
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(StRadius.md),
                    onTap: frozen
                        ? null
                        : () => Navigator.of(context).pushNamed('/recordings'),
                    child: const _MetricCard(
                      icon: Icons.mic_none_rounded,
                      value: '监听关闭',
                      label: '麦克风状态',
                    ),
                  ),
                ),
                const SizedBox(width: StSpace.md),
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(StRadius.md),
                    onTap: frozen
                        ? null
                        : () =>
                              Navigator.of(context).pushNamed('/post-process'),
                    child: const _MetricCard(
                      icon: Icons.cloud_done_rounded,
                      value: '后期队列',
                      label: 'RX / True Spectral',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: StSpace.md),
            Card(
              child: ListTile(
                contentPadding: const EdgeInsets.all(StSpace.md),
                leading: Icon(
                  coreReady && auditValid
                      ? Icons.verified_user_outlined
                      : Icons.info_outline,
                  color: coreReady && auditValid
                      ? StColors.accent
                      : StColors.warning,
                ),
                title: Text(auditLabel, style: StType.label),
                subtitle: Text(auditSubtitle, style: StType.caption),
              ),
            ),
          ],
        ),
      ),
    );
  }

  double get earningValue => enrollmentAvailable ? round / 5 : 0.0;
}

Future<void> _confirmLifecycle(
  BuildContext context, {
  required String title,
  required String message,
  required String actionLabel,
  required Future<void> Function() action,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(actionLabel),
        ),
      ],
    ),
  );
  if (confirmed == true) await action();
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
    required this.icon,
    required this.value,
    required this.label,
  });
  final IconData icon;
  final String value;
  final String label;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(StSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: StColors.mutedForeground),
          const SizedBox(height: StSpace.md),
          Text(value, style: StType.label),
          const SizedBox(height: StSpace.xs),
          Text(
            label,
            style: StType.caption.copyWith(color: StColors.mutedForeground),
          ),
        ],
      ),
    ),
  );
}
