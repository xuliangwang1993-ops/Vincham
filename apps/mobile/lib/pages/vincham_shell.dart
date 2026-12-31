import 'package:material_ui/material_ui.dart';

import '../platform/support_dir.dart';

import '../bridge/generated/key_state.dart' as rust;
import '../bridge/generated/gate.dart';
import '../bridge/generated/totp_vault.dart';
import '../design/soundtitle_tokens.dart';
import '../components/field_monitor_card.dart';
import '../components/vincham_four_state_lamp.dart';
import '../services/field_monitor_service.dart';
import '../services/vincham_voice_api.dart';
import '../design/vincham_theme.dart';
import 'vincham_keys.dart';
import '../platform/settings_store.dart';
import '../gate/gate_agent_info.dart';
import '../gate/gate_tab.dart';
import '../port/port_page.dart';
import '../port/mic_occupancy.dart';
import '../services/gate_hub_client.dart';
import '../gate_lock/voice_lock_controller.dart';

/// Four-tab Vin-Cham shell: Control Panel / Gate / Port / Setting.
class VinChamShell extends StatefulWidget {
  const VinChamShell({
    super.key,
    required this.keyState,
    required this.gateReadiness,
    required this.agents,
    required this.auditValid,
    this.ssoAuthenticated = true,
    this.initialTab = 0,
    this.onSuspendKey,
    this.onRevokeKey,
    this.totpAccountsLoader,
    this.settingsPath,
    this.initialSettings,
    this.settingsSaver,
    this.voiceStatusLoader,
    this.gateHub,
    this.gateMicProvider,
    this.gatePollInterval = const Duration(seconds: 4),
    this.voiceLockController,
    this.fieldMonitorService,
  });

  final int initialTab;
  final bool ssoAuthenticated;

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

  /// Optional Gate Hub client for the Gate tab (tests).
  final GateHubClient? gateHub;

  /// Optional mic occupancy provider for the Gate tab (tests).
  final MicOccupancyProvider? gateMicProvider;

  /// Gate Hub polling interval; [Duration.zero] disables polling (tests).
  final Duration gatePollInterval;

  /// Optional voice lock controller, used by the Setting tile to show state.
  final GateVoiceLockController? voiceLockController;

  /// Optional field monitor service injection for tests.
  final FieldMonitorService? fieldMonitorService;

  @override
  State<VinChamShell> createState() => _VinChamShellState();
}

class _VinChamShellState extends State<VinChamShell> {
  static const int _gateTabIndex = 1;

  // Always default to Control (0) on all platforms.
  // Only unauthenticated/expired SSO sessions are locked to Control;
  // Red/Yellow/Green key maturity does not block entering the other tabs.
  late int _tab = widget.ssoAuthenticated ? widget.initialTab.clamp(0, 3) : 0;
  final GlobalKey _lockSectionKey = GlobalKey();
  bool _scrollToLockPending = false;

  /// Switches to the Gate tab and scrolls to its 声音锁 section.
  void _openGateLockSection() {
    setState(() {
      _tab = _gateTabIndex;
      _scrollToLockPending = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollToLockPending) return;
      _scrollToLockPending = false;
      final ctx = _lockSectionKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 250),
          alignment: 0.05,
        );
      }
    });
  }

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
      1 => GateTab(
        lockSectionKey: _lockSectionKey,
        hub: widget.gateHub,
        micProvider: widget.gateMicProvider,
        pollInterval: widget.gatePollInterval,
        authorizationText: widget.keyState == rust.KeyState.greenActive
            ? '绿钥匙可申请一次性 Challenge；验证仍需要可信声纹、语义密码和匹配的音频会话。'
            : '红钥匙仅允许低风险 denoise；其他操作需要升级为绿钥匙。',
        readinessLoaded: widget.gateReadiness != null,
      ),
      2 => PortPage(totpAccountsLoader: widget.totpAccountsLoader),
      _ => _SettingTab(
        settingsPath: widget.settingsPath,
        initialSettings: widget.initialSettings,
        settingsSaver: widget.settingsSaver,
        onOpenGateLock: _openGateLockSection,
        voiceLockController: widget.voiceLockController,
        fieldMonitorService: widget.fieldMonitorService,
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
            selectedIndex: widget.ssoAuthenticated ? _tab : 0,
            onDestinationSelected: (i) {
              if (i != 0 && !widget.ssoAuthenticated) {
                return;
              }
              setState(() => _tab = i);
            },
            destinations: [
              const NavigationDestination(
                icon: Icon(Icons.fingerprint),
                label: 'Control',
              ),
              NavigationDestination(
                icon: const Icon(Icons.hub_outlined),
                label: 'Gate',
                enabled: widget.ssoAuthenticated,
              ),
              NavigationDestination(
                icon: const Icon(Icons.login_outlined),
                label: 'Port',
                enabled: widget.ssoAuthenticated,
              ),
              NavigationDestination(
                icon: const Icon(Icons.tune_outlined),
                label: 'Settings',
                enabled: widget.ssoAuthenticated,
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

class _SettingTab extends StatefulWidget {
  const _SettingTab({
    this.settingsPath,
    this.initialSettings,
    this.settingsSaver,
    this.onOpenGateLock,
    this.voiceLockController,
    this.fieldMonitorService,
  });

  final VoidCallback? onOpenGateLock;
  final GateVoiceLockController? voiceLockController;
  final FieldMonitorService? fieldMonitorService;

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
        _GateVoiceLockLink(
          onTap: widget.onOpenGateLock,
          controller: widget.voiceLockController,
        ),
        const SizedBox(height: StSpace.md),
        FieldMonitorEntryTile(service: widget.fieldMonitorService),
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

/// Setting entry for the Gate voice lock. It only links to the Gate tab's
/// 声音锁 section; no passphrase UI or Port login lives in Setting.
class _GateVoiceLockLink extends StatefulWidget {
  const _GateVoiceLockLink({this.onTap, this.controller});

  final VoidCallback? onTap;
  final GateVoiceLockController? controller;

  @override
  State<_GateVoiceLockLink> createState() => _GateVoiceLockLinkState();
}

class _GateVoiceLockLinkState extends State<_GateVoiceLockLink> {
  late final GateVoiceLockController _c =
      widget.controller ?? GateVoiceLockController.instance;

  @override
  void initState() {
    super.initState();
    _c.addListener(_refresh);
    if (!_c.isLoaded) _c.load();
  }

  @override
  void dispose() {
    _c.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final state = !_c.isLoaded
        ? '前往 Gate 页的「声音锁」设置'
        : _c.isEnabled
        ? '已开启 · 前往 Gate 页的「声音锁」修改'
        : '未开启 · 前往 Gate 页的「声音锁」设置';
    return Card(
      key: const ValueKey('setting-gate-voice-lock-link'),
      child: ListTile(
        leading: const Icon(Icons.lock_outline_rounded),
        title: const Text('Gate 声音锁'),
        subtitle: Text(
          state,
          key: const ValueKey('setting-gate-voice-lock-state'),
        ),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: widget.onTap,
      ),
    );
  }
}
