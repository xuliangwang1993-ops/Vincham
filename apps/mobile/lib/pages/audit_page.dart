import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../bridge/generated/audit.dart';
import '../bridge/generated/error.dart';
import '../bridge/st_bridge.dart';
import '../design/soundtitle_tokens.dart';

/// Read-only audit detail page backed by the Rust Core audit tail.
///
/// It never appends events, opens the Gate, or unlocks the TOTP vault.
class AuditPage extends StatefulWidget {
  const AuditPage({super.key, this.loadEvents, this.exportJsonl});

  /// Optional reader for tests; defaults to [StBridge.getAuditTail].
  final Future<List<AuditEvent>> Function({int limit, String? cursor})?
  loadEvents;

  /// Optional read-only JSONL exporter for tests and future FRB wiring.
  /// When null, the export button stays disabled and marked as unbound.
  final Future<String> Function()? exportJsonl;

  @override
  State<AuditPage> createState() => _AuditPageState();
}

class _AuditPageState extends State<AuditPage> {
  static const int _pageSize = 50;

  final List<AuditEvent> _events = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _exporting = false;
  String? _error;
  String? _loadMoreError;
  String? _exportError;
  String? _exportNotice;

  @override
  void initState() {
    super.initState();
    _fetchInitial();
  }

  Future<List<AuditEvent>> _load({int limit = _pageSize, String? cursor}) {
    final loader = widget.loadEvents;
    if (loader != null) return loader(limit: limit, cursor: cursor);
    return StBridge.getAuditTail(limit: limit, cursor: cursor);
  }

  Future<void> _fetchInitial() async {
    try {
      final page = await _load(limit: _pageSize);
      if (!mounted) return;
      setState(() {
        _events
          ..clear()
          ..addAll(page);
        _loading = false;
        _hasMore = page.isNotEmpty;
      });
    } on SoundTitleError catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _reload() {
    setState(() {
      _loading = true;
      _error = null;
      _loadMoreError = null;
      _hasMore = true;
      _events.clear();
    });
    return _fetchInitial();
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _events.isEmpty) return;
    final cursor = _events.last.eventId;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final page = await _load(limit: _pageSize, cursor: cursor);
      if (!mounted) return;
      setState(() {
        _events.addAll(page);
        _loadingMore = false;
        _hasMore = page.isNotEmpty;
      });
    } on SoundTitleError catch (error) {
      if (!mounted) return;
      setState(() {
        _loadMoreError = error.message;
        _loadingMore = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loadMoreError = error.toString();
        _loadingMore = false;
      });
    }
  }

  Future<void> _exportJsonl() async {
    final exporter = widget.exportJsonl;
    if (exporter == null || _exporting) return;
    setState(() {
      _exporting = true;
      _exportError = null;
      _exportNotice = null;
    });
    try {
      final jsonl = await exporter();
      await Clipboard.setData(ClipboardData(text: jsonl));
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _exportNotice = '已复制 JSONL 到剪贴板';
      });
    } on SoundTitleError catch (error) {
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _exportError = error.message;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _exportError = error.toString();
      });
    }
  }

  Widget _buildExportCard() {
    final exporterAvailable = widget.exportJsonl != null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(StSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('只读导出', style: StType.title),
            const SizedBox(height: StSpace.xs),
            Text(
              '从 Rust Core 读取完整审计链并复制 JSONL 到剪贴板；不追加事件，也不写入本地文件。',
              style: StType.body.copyWith(color: StColors.mutedForeground),
            ),
            const SizedBox(height: StSpace.md),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: OutlinedButton.icon(
                key: const ValueKey('audit-export-jsonl'),
                onPressed: exporterAvailable && !_exporting
                    ? _exportJsonl
                    : null,
                icon: const Icon(Icons.copy_all_outlined),
                label: Text(_exporting ? '导出中…' : '导出 JSONL'),
              ),
            ),
            if (!exporterAvailable) ...[
              const SizedBox(height: StSpace.sm),
              Text(
                '待绑定：FRB 导出绑定尚未生成，按钮暂不可用。',
                style: StType.caption.copyWith(color: StColors.warning),
              ),
            ],
            if (_exportNotice != null) ...[
              const SizedBox(height: StSpace.sm),
              Text(
                _exportNotice!,
                style: StType.caption.copyWith(color: StColors.accent),
              ),
            ],
            if (_exportError != null) ...[
              const SizedBox(height: StSpace.sm),
              Text(
                _exportError!,
                style: StType.body.copyWith(color: StColors.redKey),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('审计明细', style: StType.title)),
    body: ListView(
      padding: const EdgeInsets.all(StSpace.lg),
      children: [
        Text('只读审计明细', style: StType.display),
        const SizedBox(height: StSpace.sm),
        Text(
          '只读，不写事件；仅展示 SQLite 审计链中的真实事件，不打开 Gate 或 TOTP 保险库。',
          style: StType.body.copyWith(color: StColors.mutedForeground),
        ),
        const SizedBox(height: StSpace.xs),
        Text(
          '外部回滚锚点未接入',
          style: StType.caption.copyWith(color: StColors.warning),
        ),
        const SizedBox(height: StSpace.lg),
        _buildExportCard(),
        const SizedBox(height: StSpace.lg),
        ..._buildBody(),
      ],
    ),
  );

  List<Widget> _buildBody() {
    if (_loading) {
      return const [
        Card(
          child: Padding(
            padding: EdgeInsets.all(StSpace.lg),
            child: Column(
              children: [
                SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(height: StSpace.md),
                Text('加载中…', style: StType.body),
              ],
            ),
          ),
        ),
      ];
    }
    if (_error != null) {
      return [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  size: 36,
                  color: StColors.redKey,
                ),
                const SizedBox(height: StSpace.md),
                const Text('审计明细加载失败', style: StType.title),
                const SizedBox(height: StSpace.sm),
                Text(
                  _error!,
                  style: StType.body.copyWith(color: StColors.mutedForeground),
                ),
                const SizedBox(height: StSpace.md),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: OutlinedButton(
                    onPressed: _reload,
                    child: const Text('重试'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ];
    }
    if (_events.isEmpty) {
      return [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.inbox_outlined,
                  size: 36,
                  color: StColors.mutedForeground,
                ),
                const SizedBox(height: StSpace.md),
                const Text('暂无审计事件', style: StType.title),
                const SizedBox(height: StSpace.sm),
                Text(
                  'SQLite 审计链中还没有记录；事件出现后会按真实数据列出。',
                  style: StType.body.copyWith(color: StColors.mutedForeground),
                ),
              ],
            ),
          ),
        ),
      ];
    }
    return [
      for (final event in _events) ...[
        _AuditEventCard(event: event),
        const SizedBox(height: StSpace.md),
      ],
      if (_loadMoreError != null) ...[
        Text(
          _loadMoreError!,
          style: StType.body.copyWith(color: StColors.redKey),
        ),
        const SizedBox(height: StSpace.sm),
      ],
      if (_hasMore)
        SizedBox(
          width: double.infinity,
          height: 52,
          child: OutlinedButton(
            onPressed: _loadingMore ? null : _loadMore,
            child: Text(_loadingMore ? '加载中…' : '加载更多'),
          ),
        )
      else
        Padding(
          padding: const EdgeInsets.symmetric(vertical: StSpace.sm),
          child: Center(
            child: Text(
              '已到最早事件',
              style: StType.caption.copyWith(color: StColors.mutedForeground),
            ),
          ),
        ),
    ];
  }
}

class _AuditEventCard extends StatelessWidget {
  const _AuditEventCard({required this.event});

  final AuditEvent event;

  @override
  Widget build(BuildContext context) => Card(
    key: ValueKey('audit-event-${event.eventId}'),
    child: Padding(
      padding: const EdgeInsets.all(StSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _EventField(label: 'event_type', value: event.eventType),
          const SizedBox(height: StSpace.sm),
          _EventField(label: 'outcome', value: event.outcome),
          const SizedBox(height: StSpace.sm),
          _EventField(label: 'actor', value: event.actor),
          const SizedBox(height: StSpace.sm),
          _EventField(
            label: '时间（本地）',
            value: _formatLocalTime(event.timestampMs),
          ),
          const SizedBox(height: StSpace.sm),
          _EventField(
            label: 'event_hash 前缀',
            value: _hashPrefix(event.eventHash),
          ),
        ],
      ),
    ),
  );
}

class _EventField extends StatelessWidget {
  const _EventField({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: StType.label.copyWith(color: StColors.mutedForeground),
      ),
      const SizedBox(height: StSpace.xs),
      Text(value, style: StType.body),
    ],
  );
}

String _twoDigits(int value) => value.toString().padLeft(2, '0');

String _formatLocalTime(Object timestampMs) {
  final int millis = timestampMs is BigInt
      ? timestampMs.toInt()
      : timestampMs as int;
  final local = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
  return '${local.year}-${_twoDigits(local.month)}-${_twoDigits(local.day)} '
      '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}:'
      '${_twoDigits(local.second)}';
}

String _hashPrefix(String eventHash) =>
    eventHash.length <= 12 ? eventHash : eventHash.substring(0, 12);
