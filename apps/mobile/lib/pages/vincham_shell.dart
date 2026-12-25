import 'package:material_ui/material_ui.dart';

import '../bridge/generated/key_state.dart' as rust;
import '../bridge/generated/gate.dart';
import '../bridge/generated/totp_vault.dart';
import '../bridge/st_bridge.dart';
import '../design/soundtitle_tokens.dart';
import 'vincham_keys.dart';
import 'gate_page.dart';
import 'totp_page.dart';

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
    this.totpAccountsLoader,
  });

  final rust.KeyState? keyState;
  final GateReadiness? gateReadiness;
  final List<GateAgentInfo> agents;
  final bool auditValid;
  final Future<void> Function()? onSuspendKey;
  final Future<void> Function()? onRevokeKey;

  /// Optional override for tests; defaults to [StBridge.totpListAccounts].
  final Future<List<TotpAccountSummary>> Function()? totpAccountsLoader;

  @override
  State<VinChamShell> createState() => _VinChamShellState();
}

class _VinChamShellState extends State<VinChamShell> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final body = switch (_tab) {
      0 => _ControlTab(widget: widget),
      1 => _GateTab(widget: widget),
      2 => _PortTab(widget: widget),
      _ => const _SettingTab(),
    };
    return Scaffold(
      body: SafeArea(child: body),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.fingerprint),
            label: 'Control',
          ),
          NavigationDestination(icon: Icon(Icons.hub_outlined), label: 'Gate'),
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
    );
  }
}

class _ControlTab extends StatelessWidget {
  const _ControlTab({required this.widget});
  final VinChamShell widget;

  @override
  Widget build(BuildContext context) {
    final state = widget.keyState;
    final green = state == rust.KeyState.greenActive;
    final round = state == null ? 0 : 4;
    return ListView(
      padding: const EdgeInsets.all(StSpace.md),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                Text('VIN·CHAM', style: StType.label),
                SizedBox(height: StSpace.xs),
                Text('身份中枢', style: StType.display),
              ],
            ),
            TourbillonRing(round: green ? 5 : round),
          ],
        ),
        const SizedBox(height: StSpace.md),
        Center(
          child: RedLanternKey(lit: green, progress: round / 5),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(green ? '绿钥匙 · 已上弦' : '红钥匙 · 未验证', style: StType.title),
                const SizedBox(height: StSpace.sm),
                Text(
                  green
                      ? '已通过声纹与审计核验；Gate / Port 可消费本人确认令牌。'
                      : '红钥匙悬顶。身份未确认，授权入口关闭。',
                  style: StType.body,
                ),
                const SizedBox(height: StSpace.md),
                LinearProgressIndicator(
                  value: (round / 5).clamp(0, 1),
                  minHeight: 8,
                ),
                const SizedBox(height: StSpace.xs),
                Text('采样 $round / 5 轮', style: StType.caption),
              ],
            ),
          ),
        ),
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
        const SizedBox(height: StSpace.md),
        GreenJadeKey(progress: round / 5, lit: green),
        if (!widget.auditValid)
          const Padding(
            padding: EdgeInsets.only(top: StSpace.sm),
            child: Text('审计链校验未通过：授权保持关闭。', style: StType.caption),
          ),
      ],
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

class _PortTab extends StatefulWidget {
  const _PortTab({required this.widget});
  final VinChamShell widget;

  @override
  State<_PortTab> createState() => _PortTabState();
}

class _PortTabState extends State<_PortTab> {
  late Future<List<TotpAccountSummary>> _accounts;

  @override
  void initState() {
    super.initState();
    _accounts = _loadAccounts();
  }

  Future<List<TotpAccountSummary>> _loadAccounts() async {
    final loader =
        widget.widget.totpAccountsLoader ?? StBridge.totpListAccounts;
    try {
      return await loader();
    } on Object {
      return const <TotpAccountSummary>[];
    }
  }

  void _reload() {
    setState(() {
      _accounts = _loadAccounts();
    });
  }

  Future<void> _openTotpManager() async {
    await Navigator.of(context).pushNamed('/totp');
    if (mounted) _reload();
  }

  Future<void> _openAccount() async {
    await Navigator.of(context).pushNamed('/account');
  }

  Future<void> _openReadPage(TotpAccountSummary account) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => TotpReadPage(account: account)),
    );
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(StSpace.md),
    children: [
      Text('Port', style: StType.display),
      const SizedBox(height: StSpace.sm),
      Text('TOTP 验证码读码 + 账号登录', style: StType.caption),
      const SizedBox(height: StSpace.md),
      FutureBuilder<List<TotpAccountSummary>>(
        future: _accounts,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Card(
              child: Padding(
                padding: EdgeInsets.all(StSpace.md),
                child: Center(child: CircularProgressIndicator()),
              ),
            );
          }
          final accounts = snapshot.hasError
              ? const <TotpAccountSummary>[]
              : snapshot.data ?? const <TotpAccountSummary>[];
          if (accounts.isEmpty) {
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(StSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('验证码仓库尚未打开', style: StType.title),
                    const SizedBox(height: StSpace.sm),
                    Text(
                      '可先粘贴网站提供的 otpauth:// 链接，打开或添加验证码账号。',
                      style: StType.body,
                    ),
                    const SizedBox(height: StSpace.md),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _openTotpManager,
                        icon: const Icon(Icons.link_rounded),
                        label: const Text('粘贴 otpauth:// 链接'),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(StSpace.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('TOTP 账号', style: StType.title),
                  const SizedBox(height: StSpace.sm),
                  for (final account in accounts)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(
                        Icons.pin_outlined,
                        color: StColors.accent,
                      ),
                      title: Text(
                        account.issuer.isEmpty
                            ? account.label
                            : '${account.issuer} · ${account.label}',
                      ),
                      subtitle: Text(
                        '${account.algorithm} · ${account.digits} 位 · ${account.periodMs ~/ 1000} 秒',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _openReadPage(account),
                    ),
                  const SizedBox(height: StSpace.sm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _openTotpManager,
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('粘贴 otpauth:// 链接'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
      const SizedBox(height: StSpace.md),
      Card(
        child: ListTile(
          leading: const Icon(Icons.login_rounded, color: StColors.accent),
          title: const Text('登录 / 二次认证'),
          subtitle: const Text('打开 SoundTitle 账号登录与二次认证'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _openAccount,
        ),
      ),
      const SizedBox(height: StSpace.md),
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
