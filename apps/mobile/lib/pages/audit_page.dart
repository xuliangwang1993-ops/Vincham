import 'package:material_ui/material_ui.dart';

import '../design/soundtitle_tokens.dart';

/// Read-only audit detail page.
///
/// The Rust Core already exposes `get_audit_tail` (read-only, paginated,
/// chronological), but the generated Dart bridge and [StBridge] do not yet
/// expose `getAuditTail`. Until they do, this page shows an explicit
/// "not wired" state and never fabricates audit events.
class AuditPage extends StatelessWidget {
  const AuditPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('审计明细', style: StType.title)),
    body: ListView(
      padding: const EdgeInsets.all(StSpace.lg),
      children: [
        Text('只读审计明细', style: StType.display),
        const SizedBox(height: StSpace.sm),
        Text(
          '查看 SQLite 审计链中的真实事件；只读，不追加记录，也不打开 Gate 或 TOTP 保险库。',
          style: StType.body.copyWith(color: StColors.mutedForeground),
        ),
        const SizedBox(height: StSpace.lg),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.link_off_rounded,
                  size: 36,
                  color: StColors.warning,
                ),
                const SizedBox(height: StSpace.md),
                const Text('审计明细接口未接入', style: StType.title),
                const SizedBox(height: StSpace.sm),
                Text(
                  'StBridge 尚未提供 getAuditTail，当前无法读取真实审计事件。',
                  style: StType.body.copyWith(color: StColors.mutedForeground),
                ),
                const SizedBox(height: StSpace.md),
                const Divider(color: StColors.divider),
                const _StatusRow(
                  icon: Icons.memory_rounded,
                  label: 'Rust Core',
                  value: '已提供 get_audit_tail（只读分页）',
                ),
                const _StatusRow(
                  icon: Icons.hub_outlined,
                  label: 'Dart 桥接',
                  value: 'StBridge.getAuditTail 尚未生成',
                ),
                const _StatusRow(
                  icon: Icons.list_alt_outlined,
                  label: '事件列表',
                  value: '未加载，不显示占位事件',
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),
        const Card(
          child: Padding(
            padding: EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('接入后的展示字段', style: StType.label),
                SizedBox(height: StSpace.sm),
                Text(
                  'event_id · event_type · actor · outcome · timestamp_ms',
                  style: StType.mono,
                ),
                SizedBox(height: StSpace.xs),
                Text(
                  'payload_sha256 · previous_hash · event_hash',
                  style: StType.mono,
                ),
                SizedBox(height: StSpace.sm),
                Text('接通后按最新事件向前分页，每页按时间正序排列。', style: StType.caption),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: StSpace.xs),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: StColors.mutedForeground),
        const SizedBox(width: StSpace.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: StType.label),
              const SizedBox(height: StSpace.xs),
              Text(
                value,
                style: StType.body.copyWith(color: StColors.mutedForeground),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}
