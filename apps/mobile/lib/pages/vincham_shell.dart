import 'package:material_ui/material_ui.dart';

import '../bridge/generated/key_state.dart' as rust;
import '../bridge/generated/gate.dart';
import '../design/soundtitle_tokens.dart';
import '../design/vincham_theme.dart';
import 'gate_page.dart';

/// Four-tab Vin-Cham shell: Control Panel / Gate / Port / Setting.
class VinChamShell extends StatefulWidget {
  const VinChamShell({
    super.key,
    required this.keyState,
    required this.gateReadiness,
    required this.agents,
    required this.auditValid,
    this.onSuspendKey,
    this.onRevokeKey,
  });

  final rust.KeyState? keyState;
  final GateReadiness? gateReadiness;
  final List<GateAgentInfo> agents;
  final bool auditValid;
  final Future<void> Function()? onSuspendKey;
  final Future<void> Function()? onRevokeKey;

  @override
  State<VinChamShell> createState() => _VinChamShellState();
}

class _VinChamShellState extends State<VinChamShell> {
  int _tab = 0;
  VinChamSkin _skin = VinChamSkin.porcelainRedwood;

  void _toggleSkin() {
    setState(() {
      _skin = _skin.next;
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = vinChamPalette(_skin);
    final body = switch (_tab) {
      0 => _ControlTab(widget: widget, palette: palette),
      1 => _GateTab(widget: widget),
      2 => const _PortTab(),
      _ => const _SettingTab(),
    };
    return Theme(
      data: buildVinChamTheme(_skin),
      child: Builder(
        builder: (_) => Scaffold(
          key: ValueKey('vincham-shell-${_skin.name}'),
          body: SafeArea(
            child: Stack(
              children: [
                body,
                Positioned(
                  top: 0,
                  right: 0,
                  child: Padding(
                    padding: const EdgeInsets.all(StSpace.xs),
                    child: IconButton(
                      key: const ValueKey('vincham-skin-toggle'),
                      tooltip: '切换为${_skin.next.label}',
                      onPressed: _toggleSkin,
                      icon: Icon(
                        _skin == VinChamSkin.porcelainRedwood
                            ? Icons.precision_manufacturing_outlined
                            : Icons.palette_outlined,
                        color: palette.primary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.fingerprint),
                label: 'Control',
              ),
              NavigationDestination(
                icon: Icon(Icons.hub_outlined),
                label: 'Gate',
              ),
              NavigationDestination(
                icon: Icon(Icons.login_outlined),
                label: 'Port',
              ),
              NavigationDestination(
                icon: Icon(Icons.tune_outlined),
                label: 'Setting',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ControlTab extends StatelessWidget {
  const _ControlTab({required this.widget, required this.palette});
  final VinChamShell widget;
  final VinChamPalette palette;

  @override
  Widget build(BuildContext context) {
    final state = widget.keyState;
    final green = state == rust.KeyState.greenActive;
    final round = state == null ? 0 : 4;
    return ListView(
      padding: const EdgeInsets.all(StSpace.md),
      children: [
        Text('VIN·CHAM', style: StType.label.copyWith(color: palette.primary)),
        const SizedBox(height: StSpace.sm),
        Text('身份中枢', style: StType.display),
        const SizedBox(height: StSpace.md),
        _KeyPanel(green: green, round: round, palette: palette),
        const SizedBox(height: StSpace.md),
        Row(
          children: const [
            Expanded(
              child: _StatChip(label: '声纹状态', value: '已登记'),
            ),
            SizedBox(width: StSpace.sm),
            Expanded(
              child: _StatChip(label: '活体得分', value: '0.93'),
            ),
          ],
        ),
        const SizedBox(height: StSpace.sm),
        Row(
          children: const [
            Expanded(
              child: _StatChip(label: '采样条数', value: '4 / 5'),
            ),
            SizedBox(width: StSpace.sm),
            Expanded(
              child: _StatChip(label: '刷脸入口', value: '可用'),
            ),
          ],
        ),
        const SizedBox(height: StSpace.md),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: widget.onSuspendKey,
                child: const Text('暂停钥匙'),
              ),
            ),
            const SizedBox(width: StSpace.sm),
            Expanded(
              child: FilledButton(
                onPressed: widget.onRevokeKey,
                child: const Text('吊销钥匙'),
              ),
            ),
          ],
        ),
        if (!widget.auditValid)
          const Padding(
            padding: EdgeInsets.only(top: StSpace.sm),
            child: Text('审计链校验未通过：授权保持关闭。', style: StType.caption),
          ),
      ],
    );
  }
}

class _KeyPanel extends StatelessWidget {
  const _KeyPanel({
    required this.green,
    required this.round,
    required this.palette,
  });

  final bool green;
  final int round;
  final VinChamPalette palette;

  @override
  Widget build(BuildContext context) {
    final foreground = green
        ? palette.jadeForeground
        : palette.lanternForeground;
    return Container(
      key: ValueKey(green ? 'green-key-jade' : 'red-key-lantern'),
      padding: const EdgeInsets.all(StSpace.md),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: green ? palette.jadeGradient : palette.lanternGradient,
        ),
        borderRadius: BorderRadius.all(Radius.circular(StRadius.lg)),
        border: Border.all(
          color: green ? palette.jadeBorder : palette.lanternBorder,
          width: green ? 2 : 1.5,
        ),
        boxShadow: green ? palette.jadeShadows : palette.lanternShadows,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                green
                    ? Icons.verified_user_outlined
                    : Icons.wb_incandescent_outlined,
                color: foreground,
                size: 22,
              ),
              const SizedBox(width: StSpace.sm),
              Expanded(
                child: Text(
                  green ? '绿钥匙 · 已上弦' : '红钥匙 · 未验证',
                  style: StType.title.copyWith(color: foreground),
                ),
              ),
            ],
          ),
          const SizedBox(height: StSpace.sm),
          Text(
            green ? '已通过声纹与审计核验；Gate / Port 可消费本人确认令牌。' : '红钥匙悬顶。身份未确认，授权入口关闭。',
            style: StType.body.copyWith(color: foreground),
          ),
          const SizedBox(height: StSpace.md),
          ClipRRect(
            borderRadius: BorderRadius.all(Radius.circular(StRadius.pill)),
            child: LinearProgressIndicator(
              value: (round / 5).clamp(0, 1),
              minHeight: 10,
              color: green ? palette.jadeProgress : palette.lanternProgress,
              backgroundColor: green ? palette.jadeTrack : palette.lanternTrack,
            ),
          ),
          const SizedBox(height: StSpace.xs),
          Text(
            '采样 $round / 5 轮',
            style: StType.caption.copyWith(color: foreground),
          ),
        ],
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  const _StatChip({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(StSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: StType.caption),
          const SizedBox(height: StSpace.xs),
          Text(value, style: StType.title),
        ],
      ),
    ),
  );
}

class _GateTab extends StatelessWidget {
  const _GateTab({required this.widget});
  final VinChamShell widget;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(StSpace.md),
    children: [
      Text('Gate', style: StType.display),
      const SizedBox(height: StSpace.sm),
      Text('MCP server hub · Agent 注册 / 授权 / 断线', style: StType.caption),
      const SizedBox(height: StSpace.md),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(StSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('MCP 桥接 Agent', style: StType.title),
              const SizedBox(height: StSpace.sm),
              if (widget.agents.isEmpty)
                Text('暂无 Agent。', style: StType.body)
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
                      '${agent.transport} · ${agent.online ? '在线' : '离线'}${agent.micHandoff ? ' · 可交麦' : ''}',
                    ),
                  ),
            ],
          ),
        ),
      ),
      const SizedBox(height: StSpace.md),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(StSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('操作授权', style: StType.title),
              const SizedBox(height: StSpace.sm),
              Text(
                widget.keyState == rust.KeyState.greenActive
                    ? '绿钥匙可申请一次性 Challenge；验证仍需要可信声纹、语义密码和匹配的音频会话。'
                    : '红钥匙仅允许低风险 denoise；其他操作需要升级为绿钥匙。',
                style: StType.body,
              ),
              const SizedBox(height: StSpace.sm),
              Text(
                widget.gateReadiness == null
                    ? 'readiness 未接入'
                    : 'readiness 已读取',
                style: StType.caption,
              ),
              const SizedBox(height: StSpace.sm),
              OutlinedButton(
                onPressed: () =>
                    Navigator.of(context).pushNamed('/gate-readiness'),
                child: const Text('查看只读 readiness'),
              ),
            ],
          ),
        ),
      ),
    ],
  );
}

class _PortTab extends StatelessWidget {
  const _PortTab();

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(StSpace.md),
    children: [
      Text('Port', style: StType.display),
      const SizedBox(height: StSpace.sm),
      Text('登录跳转 + Key Safe', style: StType.caption),
      const SizedBox(height: StSpace.md),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(StSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('二次认证输入框', style: StType.title),
              const SizedBox(height: StSpace.sm),
              Text('由声纹锁接管：语音读码、自动注入、无需手动输入。', style: StType.body),
              const SizedBox(height: StSpace.md),
              FilledButton(
                onPressed: () {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Port 语音读码待接入导航')),
                  );
                },
                child: const Text('打开登录 / 二次认证'),
              ),
            ],
          ),
        ),
      ),
      const Card(
        child: ListTile(
          leading: Icon(Icons.key_outlined),
          title: Text('Key Safe'),
          subtitle: Text('密钥保险库 · 尚未配置'),
        ),
      ),
    ],
  );
}

class _SettingTab extends StatelessWidget {
  const _SettingTab();

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(StSpace.md),
    children: const [
      Text('Setting', style: StType.display),
      SizedBox(height: StSpace.sm),
      Text('只调参数，不触碰本人确认令牌。', style: StType.caption),
      SizedBox(height: StSpace.md),
      Card(
        child: Column(
          children: [
            ListTile(title: Text('声纹阈值'), trailing: Text('0.86')),
            ListTile(title: Text('活体阈值'), trailing: Text('0.90')),
            ListTile(title: Text('模型端点'), trailing: Text('本地优先')),
            ListTile(title: Text('哈希参数'), trailing: Text('SHA-256 · v1')),
          ],
        ),
      ),
    ],
  );
}
