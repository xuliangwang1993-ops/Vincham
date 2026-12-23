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
  });
  final bool isGreen;
  final int round;
  final bool coreReady;
  final bool enrollmentAvailable;
  final bool auditValid;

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
                  label: isGreen ? '绿钥匙' : (coreReady ? '红钥匙' : '未连接'),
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
                                          ? '首日保护已启用'
                                          : 'Rust Core 未初始化'),
                                style: StType.title,
                              ),
                              const SizedBox(height: StSpace.xs),
                              Text(
                                isGreen
                                    ? '高风险操作仍需真实采集与可信 Gate 令牌'
                                    : coreReady
                                    ? '完成 5 轮功能引导，升级为绿钥匙'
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
                      value: isGreen ? 1 : round / 5,
                      label: isGreen ? '注册完成' : '注册进度 $round / 5',
                      color: tone,
                    ),
                    const SizedBox(height: StSpace.lg),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        onPressed: coreReady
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
                  Icons.verified_user_outlined,
                  color: StColors.accent,
                ),
                title: Text(
                  auditValid ? '持久审计链有效' : '审计链待验证',
                  style: StType.label,
                ),
                subtitle: Text(
                  auditValid ? 'SHA-256 链校验通过' : coreReady ? '审计存储已持久化；完整链验证未通过' : 'Rust Core 未初始化，尚无审计校验结果',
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
