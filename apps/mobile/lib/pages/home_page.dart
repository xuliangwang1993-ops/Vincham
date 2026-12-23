import 'package:material_ui/material_ui.dart';

import '../components/st_key_badge.dart';
import '../components/st_meter.dart';
import '../design/soundtitle_tokens.dart';

class SoundTitleHomePage extends StatelessWidget {
  const SoundTitleHomePage({
    super.key,
    required this.isGreen,
    required this.round,
    this.coreReady = false,
    this.enrollmentAvailable = false,
    this.auditValid = false,
    this.startupFailed = false,
  });
  final bool isGreen;
  final int round;
  final bool coreReady;
  final bool enrollmentAvailable;
  final bool auditValid;
  final bool startupFailed;

  @override
  Widget build(BuildContext context) {
    final tone = isGreen ? StColors.greenKey : StColors.redKey;
    final soft = isGreen ? StColors.greenKeySoft : StColors.redKeySoft;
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
                Flexible(child: Text('声纹语义锁', style: StType.display)),
                StKeyBadge(
                  color: isGreen ? KeyColorView.green : KeyColorView.red,
                  label: isGreen ? '绿钥匙' : (coreReady ? '安全功能关闭' : '未连接'),
                ),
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
                            isGreen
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
                                isGreen
                                    ? '绿钥匙策略已就绪'
                                    : (coreReady
                                          ? 'Rust Core 已连接'
                                          : 'Rust Core 未初始化'),
                                style: StType.title,
                              ),
                              const SizedBox(height: StSpace.xs),
                              Text(
                                isGreen
                                    ? '高风险操作仍需真实采集与可信 Gate 令牌'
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
                    StMeter(
                      value: isGreen
                          ? 1
                          : (enrollmentAvailable ? round / 5 : 0),
                      label: isGreen
                          ? '注册完成'
                          : (enrollmentAvailable
                                ? '注册进度 $round / 5'
                                : '注册待安全密钥接入'),
                      color: tone,
                    ),
                    const SizedBox(height: StSpace.lg),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        onPressed:
                            coreReady && auditValid && enrollmentAvailable
                            ? () =>
                                  Navigator.of(context)
                                      .pushNamed(isGreen ? '/gate' : '/enroll')
                            : null,
                        icon: Icon(
                          isGreen
                              ? Icons.shield_rounded
                              : Icons.arrow_forward_rounded,
                        ),
                        label: Text(isGreen ? '测试 Gate' : '继续注册'),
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
                    onTap: () => Navigator.of(context).pushNamed('/recordings'),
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
                    onTap: () =>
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
                contentPadding: EdgeInsets.all(StSpace.md),
                leading: Icon(
                  coreReady && auditValid
                      ? Icons.verified_user_outlined
                      : Icons.info_outline,
                  color: coreReady && auditValid
                      ? StColors.accent
                      : StColors.warning,
                ),
                title: Text(
                  coreReady && auditValid
                      ? 'SQLite 审计链一致'
                      : startupFailed
                      ? '初始化失败，无法验证审计链'
                      : coreReady
                      ? '审计链校验失败'
                      : '审计链待验证',
                  style: StType.label,
                ),
                subtitle: Text(
                  coreReady && auditValid
                      ? 'SQLite事件序列与 SHA-256 一致；外部回滚锚点未接入'
                      : coreReady
                      ? '未通过校验，授权保持关闭'
                      : 'Rust Core 未初始化，尚无审计校验结果',
                  style: StType.caption,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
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
