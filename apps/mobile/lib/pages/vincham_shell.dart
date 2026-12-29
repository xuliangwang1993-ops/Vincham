import 'package:material_ui/material_ui.dart';

import '../platform/support_dir.dart';

import '../bridge/generated/key_state.dart' as rust;
import '../bridge/generated/gate.dart';
import '../bridge/generated/totp_vault.dart';
import '../bridge/st_bridge.dart';
import '../design/soundtitle_tokens.dart';
import '../components/vincham_four_state_lamp.dart';
import '../services/vincham_voice_api.dart';
import '../design/vincham_theme.dart';
import 'vincham_keys.dart';
import '../platform/settings_store.dart';
import 'gate_page.dart';
import 'port_main_page.dart';
import 'totp_page.dart';
import '../util/platform_int.dart';
import '../gate_lock/gate_voice_lock_settings.dart';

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
    this.settingsPath,
    this.initialSettings,
    this.settingsSaver,
    this.voiceStatusLoader,
  });

  final rust.KeyState? keyState;
  final GateReadiness? gateReadiness;
  final List<GateAgentInfo> agents;
  final bool auditValid;
  final Future<void> Function()? onSuspendKey;
  final Future<void> Function()? onRevokeKey;

  /// Optional override for tests; defaults to [StBridge.totpListAccounts].
  final Future<List<TotpAccountSummary>> Function()? totpAccountsLoader;

  /// Optional JSON file path override for tests or embedded hosts.
  final String? settingsPath;

  /// Optional pre-loaded settings for tests / embedded hosts (skips disk read).
  final VoiceSettings? initialSettings;

  /// Optional saver for tests; defaults to [SettingsStore.save].
  final Future<void> Function(String path, VoiceSettings settings)?
  settingsSaver;

  /// Optional voice status loader; defaults to the aug backend `/api/state`.
  final Future<Map<String, dynamic>?> Function()? voiceStatusLoader;

  @override
  State<VinChamShell> createState() => _VinChamShellState();
}

class _VinChamShellState extends State<VinChamShell> {
  // The /port-app/ deployment opens straight on the Port main page.
  int _tab = Uri.base.path.startsWith('/port-app') ? 2 : 0;
  VinChamSkin _skin = VinChamSkin.porcelainRedwood;

  @override
  Widget build(BuildContext context) {
    final palette = vinChamPaletteFor(_skin);
    final body = switch (_tab) {
      0 => _ControlTab(
        widget: widget,
        palette: palette,
        statusLoader: widget.voiceStatusLoader,
      ),
      1 => _GateTab(widget: widget),
      2 => PortMainPage(
        onOpenTotp: () => Navigator.of(context).pushNamed('/totp'),
      ),
      _ => _SettingTab(
        settingsPath: widget.settingsPath,
        initialSettings: widget.initialSettings,
        settingsSaver: widget.settingsSaver,
      ),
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
                      onPressed: () => setState(() => _skin = _skin.next),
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

class _ControlTab extends StatefulWidget {
  const _ControlTab({
    required this.widget,
    required this.palette,
    this.statusLoader,
  });
  final VinChamShell widget;
  final VinChamPalette palette;
  final Future<Map<String, dynamic>?> Function()? statusLoader;

  @override
  State<_ControlTab> createState() => _ControlTabState();
}

class _ControlTabState extends State<_ControlTab> {
  static final VinChamVoiceApi _sharedApi = VinChamVoiceApi();
  Map<String, dynamic>? _voiceState;
  bool _loaded = false;

  Future<Map<String, dynamic>?> Function() get _loader =>
      widget.statusLoader ?? _sharedApi.fetchState;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final state = await _loader();
    if (!mounted) return;
    setState(() {
      _voiceState = state;
      _loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final state = widget.widget.keyState;
    final green = state == rust.KeyState.greenActive;
    final round = state == null ? 0 : 4;
    final vs = _voiceState;
    final thresholds = vs?['thresholds'];
    final minSamples = thresholds is Map
        ? (thresholds['min_samples'] as num?)?.toInt() ?? 5
        : 5;
    final sampleCount = (vs?['sample_count'] as num?)?.toInt() ?? 0;
    final voicedSeconds = (vs?['voiced_seconds'] as num?)?.toDouble() ?? 0;
    final consistency = (vs?['consistency'] as num?)?.toDouble();
    final score = (vs?['score'] as num?)?.toDouble();
    final qualityValue = consistency != null
        ? consistency.toStringAsFixed(2)
        : score != null
        ? score.toStringAsFixed(1)
        : '未接通';
    return ListView(
      padding: const EdgeInsets.all(StSpace.sm),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'VIN·CHAM',
                  style: StType.label.copyWith(color: palette.primary),
                ),
                const SizedBox(height: StSpace.sm),
                Text('身份中枢', style: StType.display),
              ],
            ),
            TourbillonRing(round: green ? 5 : round),
          ],
        ),
        const SizedBox(height: StSpace.sm),
        _KeyPanel(green: green, round: round, palette: palette, state: state),
        const SizedBox(height: StSpace.sm),
        VinChamFourStateLamp(state: vs, onRefresh: _refresh),
        Row(
          children: [
            Expanded(
              child: _StatChip(
                label: '声纹状态',
                value: vs == null
                    ? (_loaded ? '未登录/未接通' : '查询中…')
                    : (vs['identity_registered'] == true ? '已登记' : '未通过，未接通'),
              ),
            ),
            const SizedBox(width: StSpace.sm),
            Expanded(
              child: _StatChip(label: '活体得分', value: qualityValue),
            ),
          ],
        ),
        const SizedBox(height: StSpace.sm),
        Row(
          children: [
            Expanded(
              child: _StatChip(
                label: '采样条数',
                value: vs == null
                    ? '未接通'
                    : '$sampleCount / $minSamples（${voicedSeconds.toStringAsFixed(1)}s）',
              ),
            ),
            const SizedBox(width: StSpace.sm),
            const Expanded(
              child: _StatChip(label: '刷脸入口', value: '系统锁屏'),
            ),
          ],
        ),
        const SizedBox(height: StSpace.sm),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: widget.widget.onSuspendKey,
                child: const Text('暂停钥匙'),
              ),
            ),
            const SizedBox(width: StSpace.sm),
            Expanded(
              child: FilledButton(
                onPressed: widget.widget.onRevokeKey,
                child: const Text('吊销钥匙'),
              ),
            ),
          ],
        ),
        const SizedBox(height: StSpace.sm),
        if (!widget.widget.auditValid)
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
    required this.state,
  });

  final rust.KeyState? state;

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
                  green
                      ? '绿钥匙 · 已上弦'
                      : state == rust.KeyState.suspended
                      ? '钥匙 · 已暂停'
                      : state == rust.KeyState.revoked
                      ? '钥匙 · 已吊销'
                      : '红钥匙 · 未验证',
                  style: StType.title.copyWith(color: foreground),
                ),
              ),
            ],
          ),
          const SizedBox(height: StSpace.sm),
          Text(
            green
                ? '已通过声纹与审计核验；Gate / Port 可消费本人确认令牌。'
                : state == rust.KeyState.suspended
                ? '核心返回：钥匙已暂停，授权入口关闭。'
                : state == rust.KeyState.revoked
                ? '核心返回：钥匙已吊销，授权入口关闭。'
                : '红钥匙悬顶。身份未确认，授权入口关闭。',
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
                        '${account.algorithm} · ${account.digits} 位 · ${platformInt64ToInt(account.periodMs) ~/ 1000} 秒',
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
      Card(
        child: Padding(
          padding: const EdgeInsets.all(StSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('2FA 统一核验与导入', style: StType.title),
              const SizedBox(height: StSpace.xs),
              Text(
                '支持短信快捷指令拉起、Google 验证器批量导入、截图/相机 OCR、邮件码与一次性链接。',
                style: StType.caption,
              ),
              const SizedBox(height: StSpace.sm),
              Wrap(
                spacing: StSpace.sm,
                runSpacing: StSpace.sm,
                children: [
                  FilledButton.icon(
                    onPressed: () =>
                        Navigator.of(context).pushNamed('/port/verify'),
                    icon: const Icon(Icons.verified_user_outlined),
                    label: const Text('统一 2FA 核验'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await Navigator.of(context).pushNamed('/port/import');
                      if (mounted) _reload();
                    },
                    icon: const Icon(Icons.qr_code_scanner_rounded),
                    label: const Text('扫码 / 截图导入 & OCR'),
                  ),
                ],
              ),
            ],
          ),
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

class _SettingTab extends StatefulWidget {
  const _SettingTab({
    this.settingsPath,
    this.initialSettings,
    this.settingsSaver,
  });

  final String? settingsPath;
  final VoiceSettings? initialSettings;
  final Future<void> Function(String path, VoiceSettings settings)?
  settingsSaver;

  @override
  State<_SettingTab> createState() => _SettingTabState();
}

class _SettingTabState extends State<_SettingTab> {
  VoiceSettings _settings = VoiceSettings.defaults;
  String? _settingsPath;
  bool _loading = true;
  bool _saving = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    final seed = widget.initialSettings;
    if (seed != null) {
      _settings = seed;
      _settingsPath = widget.settingsPath;
      _loading = false;
      return;
    }
    _load();
  }

  Future<String?> _resolveSettingsPath() async {
    final override = widget.settingsPath;
    if (override != null) return override;
    try {
      final support = await applicationSupportPath();
      return '$support/soundtitle/voice-settings.json';
    } on Object {
      return null;
    }
  }

  Future<void> _load() async {
    final path = await _resolveSettingsPath();
    if (!mounted) return;
    if (path == null) {
      setState(() {
        _loading = false;
        _status = '本地设置存储不可用，当前仅在本次会话生效';
      });
      return;
    }
    final loaded = await SettingsStore.load(path);
    if (!mounted) return;
    setState(() {
      _settings = loaded;
      _settingsPath = path;
      _loading = false;
    });
  }

  Future<void> _save() async {
    final path = _settingsPath;
    if (path == null || _saving) return;
    setState(() {
      _saving = true;
      _status = null;
    });
    try {
      final saver = widget.settingsSaver ?? SettingsStore.save;
      await saver(path, _settings);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _status = '已保存到本地';
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _status = '保存失败，请重试';
      });
    }
  }

  void _updateSettings(VoiceSettings next) {
    setState(() {
      _settings = next;
      _status = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(StSpace.md),
      children: [
        const Text('Setting', style: StType.display),
        const SizedBox(height: StSpace.sm),
        const Text('只调参数，不触碰本人确认令牌。', style: StType.caption),
        const SizedBox(height: StSpace.md),
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ThresholdSlider(
                label: '声纹阈值',
                sliderKey: const ValueKey('voice-threshold-slider'),
                value: _settings.voiceThreshold,
                onChanged: _loading
                    ? null
                    : (value) => _updateSettings(
                        _settings.copyWith(voiceThreshold: value),
                      ),
              ),
              const Divider(height: 1),
              _ThresholdSlider(
                label: '活体阈值',
                sliderKey: const ValueKey('liveness-threshold-slider'),
                value: _settings.livenessThreshold,
                onChanged: _loading
                    ? null
                    : (value) => _updateSettings(
                        _settings.copyWith(livenessThreshold: value),
                      ),
              ),
              const Divider(height: 1),
              _ReadOnlySetting(label: '模型端点', value: _settings.modelEndpoint),
              const Divider(height: 1),
              _ReadOnlySetting(label: '哈希参数', value: _settings.hashParams),
            ],
          ),
        ),
        const SizedBox(height: StSpace.md),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            key: const ValueKey('save-settings-button'),
            onPressed: _loading || _saving || _settingsPath == null
                ? null
                : _save,
            child: Text(_saving ? '保存中…' : '保存设置'),
          ),
        ),
        if (_status != null) ...[
          const SizedBox(height: StSpace.sm),
          Text(_status!, style: StType.caption),
        ],
        const SizedBox(height: StSpace.md),
        const GateVoiceLockSettingsCard(),
      ],
    );
  }
}

class _ThresholdSlider extends StatelessWidget {
  const _ThresholdSlider({
    required this.label,
    required this.sliderKey,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final Key sliderKey;
  final double value;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    final clamped = value
        .clamp(VoiceSettings.minThreshold, VoiceSettings.maxThreshold)
        .toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        StSpace.md,
        StSpace.sm,
        StSpace.md,
        StSpace.xs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(label)),
              const SizedBox(width: StSpace.sm),
              Text(value.toStringAsFixed(2), style: StType.label),
            ],
          ),
          Slider(
            key: sliderKey,
            value: clamped,
            min: VoiceSettings.minThreshold,
            max: VoiceSettings.maxThreshold,
            divisions: 45,
            label: value.toStringAsFixed(2),
            onChanged: onChanged == null
                ? null
                : (raw) => onChanged!((raw * 100).round() / 100),
          ),
        ],
      ),
    );
  }
}

class _ReadOnlySetting extends StatelessWidget {
  const _ReadOnlySetting({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: StSpace.md,
        vertical: StSpace.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: Text(label)),
              const SizedBox(width: StSpace.sm),
              Flexible(
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  style: StType.label,
                ),
              ),
            ],
          ),
          const SizedBox(height: StSpace.xs),
          const Text('暂不支持修改', style: StType.caption),
        ],
      ),
    );
  }
}
