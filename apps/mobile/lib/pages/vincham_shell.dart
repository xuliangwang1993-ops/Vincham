import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../bridge/generated/key_state.dart' as rust;
import '../bridge/generated/gate.dart';
import '../design/soundtitle_tokens.dart';
import '../platform/settings_store.dart';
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
    this.settingsPath,
    this.initialSettings,
    this.settingsSaver,
  });

  final rust.KeyState? keyState;
  final GateReadiness? gateReadiness;
  final List<GateAgentInfo> agents;
  final bool auditValid;
  final Future<void> Function()? onSuspendKey;
  final Future<void> Function()? onRevokeKey;

  /// Optional JSON file path override for tests or embedded hosts.
  final String? settingsPath;

  /// Optional pre-loaded settings for tests / embedded hosts (skips disk read).
  final VoiceSettings? initialSettings;

  /// Optional saver for tests; defaults to [SettingsStore.save].
  final Future<void> Function(String path, VoiceSettings settings)?
  settingsSaver;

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
      2 => const _PortTab(),
      _ => _SettingTab(
        settingsPath: widget.settingsPath,
        initialSettings: widget.initialSettings,
        settingsSaver: widget.settingsSaver,
      ),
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
        Text('VIN·CHAM', style: StType.label),
        const SizedBox(height: StSpace.sm),
        Text('身份中枢', style: StType.display),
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
      final support = await getApplicationSupportDirectory();
      return '${support.path}/soundtitle/voice-settings.json';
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
