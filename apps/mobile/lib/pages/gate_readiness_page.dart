import 'package:material_ui/material_ui.dart';

import '../bridge/generated/gate.dart';
import '../bridge/st_bridge.dart';
import '../design/soundtitle_tokens.dart';
import '../gate/gate_agent_info.dart';

/// Read-only Gate readiness snapshot. It never authorizes an operation.
class GateReadinessPage extends StatefulWidget {
  const GateReadinessPage({
    super.key,
    this.readiness,
    this.loadReadiness,
    this.agents = const <GateAgentInfo>[],
  });

  /// Rust-core MCP agent registry (local IPC / MCP bridge). Shown here as
  /// readiness information; the Gate tab lists only Gate Hub services.
  final List<GateAgentInfo> agents;

  final GateReadiness? readiness;
  final Future<GateReadiness> Function()? loadReadiness;

  @override
  State<GateReadinessPage> createState() => _GateReadinessPageState();
}

class _GateReadinessPageState extends State<GateReadinessPage> {
  GateReadiness? _readiness;
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    if (widget.readiness != null && widget.loadReadiness == null) {
      _readiness = widget.readiness;
    } else {
      _readiness = widget.readiness;
      _fetchReadiness();
    }
  }

  @override
  void didUpdateWidget(covariant GateReadinessPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.loadReadiness != oldWidget.loadReadiness) {
      _fetchReadiness();
    } else if (widget.readiness != oldWidget.readiness &&
        widget.loadReadiness == null) {
      setState(() {
        _readiness = widget.readiness;
        _error = null;
        _loading = false;
      });
    }
  }

  Future<void> _fetchReadiness() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final loader = widget.loadReadiness ?? StBridge.getGateReadiness;
      final result = await loader();
      if (!mounted) return;
      setState(() {
        _readiness = result;
        _error = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _readiness = null;
        _error = error;
        _loading = false;
      });
    }
  }

  String _statusLabel() {
    if (_loading) return '加载中';
    if (_readiness != null) return '已读取';
    return '未接入';
  }

  Color _statusColor() {
    if (_loading) return StColors.mutedForeground;
    if (_readiness != null) return StColors.accent;
    return StColors.warning;
  }

  String? _unreadyReason(GateReadiness? data) {
    if (data == null) return null;
    final reasons = <String>[];
    if (!data.transportReady) {
      reasons.add('MCP / IPC 通道未就绪（transport_ready=false）');
    }
    if (!data.captureReady) {
      reasons.add('可信音频采集未就绪（capture_ready=false）');
    }
    if (reasons.isEmpty) return null;
    return '不能申请 Challenge：${reasons.join('；')}。';
  }

  @override
  Widget build(BuildContext context) {
    final data = _readiness;
    final unreadyReason = _unreadyReason(data);
    return Scaffold(
      appBar: AppBar(title: const Text('Gate 就绪状态', style: StType.title)),
      body: ListView(
        padding: const EdgeInsets.all(StSpace.lg),
        children: [
          Text('Gate 就绪状态', style: StType.display),
          const SizedBox(height: StSpace.sm),
          Text(
            '只读 readiness，不授权；授权仍需要 Gate challenge、可信声纹和语义核验。',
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
                        _statusLabel(),
                        style: StType.caption.copyWith(color: _statusColor()),
                      ),
                    ],
                  ),
                  if (_loading) ...[
                    const SizedBox(height: StSpace.sm),
                    const LinearProgressIndicator(),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: StSpace.sm),
                    Text(
                      '核心状态未接入：$_error',
                      style: StType.caption.copyWith(color: StColors.warning),
                    ),
                  ],
                  const SizedBox(height: StSpace.sm),
                  const Divider(color: StColors.divider),
                  _ReadyRow(
                    label: 'MCP / IPC 通道',
                    value: data?.transportReady,
                    loading: _loading,
                  ),
                  _ReadyRow(
                    label: '可信音频采集',
                    value: data?.captureReady,
                    loading: _loading,
                  ),
                  _ReadyRow(
                    label: '待验证 Challenge',
                    value: data?.activeChallenges,
                    loading: _loading,
                  ),
                  _ReadyRow(
                    label: '活动 Token',
                    value: data?.activeTokens,
                    loading: _loading,
                  ),
                  _ReadyRow(
                    label: '低风险 denoise',
                    value: data?.lowRiskDenoiseAllowed,
                    loading: _loading,
                  ),
                  _ReadyRow(
                    label: '绿钥匙操作',
                    value: data?.greenOperationsAllowed,
                    loading: _loading,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: StSpace.md),
          Card(
            child: ListTile(
              leading: const Icon(Icons.lock_outline, color: StColors.warning),
              title: const Text('生产授权入口关闭'),
              subtitle: Text(
                unreadyReason ?? 'readiness 为 false 或未接入时，不能申请 Challenge。',
              ),
            ),
          ),
          const SizedBox(height: StSpace.md),
          Card(
            key: const ValueKey('gate-readiness-rust-agents'),
            child: Padding(
              padding: const EdgeInsets.all(StSpace.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Rust 核心 MCP 桥接 Agent', style: StType.title),
                  const SizedBox(height: StSpace.xs),
                  const Text(
                    '本机 Rust 核心登记的 MCP / IPC Agent，只读。已连接的服务以 Gate 页的 Gate Hub 列表为准。',
                    style: StType.caption,
                  ),
                  const SizedBox(height: StSpace.sm),
                  if (widget.agents.isEmpty)
                    const Text('暂无 Agent。', style: StType.body)
                  else
                    for (final agent in widget.agents)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          agent.online
                              ? Icons.link_rounded
                              : Icons.link_off_rounded,
                        ),
                        title: Text(agent.label),
                        subtitle: Text(
                          '${agent.transport} · ${agent.online ? '在线' : '离线'}'
                          '${agent.micHandoff ? ' · 可交麦' : ''}',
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

class _ReadyRow extends StatelessWidget {
  const _ReadyRow({
    required this.label,
    required this.value,
    required this.loading,
  });

  final String label;
  final Object? value;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final text = loading && value == null
        ? '加载中'
        : value == null
        ? '未接入'
        : '$value';
    final color = loading && value == null
        ? StColors.mutedForeground
        : value == null
        ? StColors.warning
        : value == true
        ? StColors.greenKey
        : StColors.mutedForeground;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: StSpace.xs),
      child: Row(
        children: [
          Expanded(child: Text(label, style: StType.body)),
          const SizedBox(width: StSpace.sm),
          Text(text, style: StType.mono.copyWith(color: color)),
        ],
      ),
    );
  }
}
