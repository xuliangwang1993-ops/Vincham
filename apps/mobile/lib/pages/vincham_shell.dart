import 'package:material_ui/material_ui.dart';

import '../platform/support_dir.dart';

import '../bridge/generated/key_state.dart' as rust;
import '../bridge/generated/gate.dart';
import '../bridge/generated/totp_vault.dart';
import '../design/soundtitle_tokens.dart';
import '../components/field_monitor_card.dart';
import '../components/st_tab_bar.dart';
import '../components/st_card.dart';
import '../components/st_status_row.dart';
import '../components/st_buttons.dart';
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
    this.accountEmail,
    this.onSignIn,
    this.onSignOut,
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
  final String? accountEmail;
  final Future<void> Function()? onSignIn;
  final Future<void> Function()? onSignOut;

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

  VinChamSkin _skin = VinChamSkin.soundtitleNight;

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
                    padding: const EdgeInsets.only(top: 6, right: 10),
                    child: _SkinToggleButton(
                      key: const ValueKey('vincham-skin-toggle'),
                      tooltip: '切换为${_skin.next.label}',
                      onPressed: () => setState(() => _skin = _skin.next),
                      icon: _skin == VinChamSkin.soundtitleNight
                          ? Icons.palette_outlined
                          : _skin == VinChamSkin.porcelainRedwood
                          ? Icons.precision_manufacturing_outlined
                          : Icons.dark_mode_outlined,
                    ),
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: StTabBar(
            selectedIndex: widget.ssoAuthenticated ? _tab : 0,
            onSelected: (i) {
              if (i != 0 && !widget.ssoAuthenticated) {
                return;
              }
              setState(() => _tab = i);
            },
            items: [
              const StTabItem(icon: Icons.fingerprint, label: 'Control'),
              StTabItem(
                icon: Icons.hub_outlined,
                label: 'Gate',
                enabled: widget.ssoAuthenticated,
              ),
              StTabItem(
                icon: Icons.login_outlined,
                label: 'Port',
                enabled: widget.ssoAuthenticated,
              ),
              StTabItem(
                icon: Icons.tune_outlined,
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

/// 36x36 icon button (radius 12, 5% white fill) used in page title rows.
class _SkinToggleButton extends StatelessWidget {
  const _SkinToggleButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
    required this.icon,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: StColors.chipSurface,
        borderRadius: BorderRadius.circular(StRadius.md),
        child: InkWell(
          borderRadius: BorderRadius.circular(StRadius.md),
          onTap: onPressed,
          child: SizedBox(
            width: 36,
            height: 36,
            child: Icon(icon, size: 18, color: StColors.mutedForeground),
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
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        StSpace.page,
        10,
        StSpace.page,
        20,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'VIN·CHAM',
                    style: StType.groupLabel.copyWith(color: StColors.accentText),
                  ),
                  const SizedBox(height: 6),
                  const Text('身份中枢', style: StType.display),
                  const SizedBox(height: 6),
                  const Text(
                    '声纹语义锁 · 授权与安全状态',
                    style: StType.caption,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: TourbillonRing(round: green ? 5 : round),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (!widget.widget.ssoAuthenticated)
          _SignInBanner(onSignIn: widget.widget.onSignIn),
        if (widget.widget.ssoAuthenticated)
          _AccountRow(
            email: widget.widget.accountEmail,
            onSignOut: widget.widget.onSignOut,
          ),
        _KeyPanel(green: green, round: round, palette: palette, state: state),
        const SizedBox(height: 10),
        VinChamFourStateLamp(state: vs, onRefresh: _refresh),
        const SizedBox(height: 10),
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
            const SizedBox(width: StSpace.gap),
            Expanded(
              child: _StatChip(label: '活体得分', value: qualityValue),
            ),
          ],
        ),
        const SizedBox(height: 10),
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
            const SizedBox(width: StSpace.gap),
            const Expanded(
              child: _StatChip(label: '刷脸入口', value: '系统锁屏'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: StSecondaryButton(
                label: '暂停钥匙',
                onPressed: widget.widget.onSuspendKey,
              ),
            ),
            const SizedBox(width: StSpace.gap),
            Expanded(
              child: StPrimaryButton(
                label: '吊销钥匙',
                height: 44,
                onPressed: widget.widget.onRevokeKey,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (!widget.widget.auditValid)
          const Padding(
            padding: EdgeInsets.only(top: StSpace.sm),
            child: Text('审计链校验未通过：授权保持关闭。', style: StType.caption),
          ),
        ],
      ),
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
      padding: const EdgeInsets.all(StSpace.cardPad),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: green ? palette.jadeGradient : palette.lanternGradient,
        ),
        borderRadius: BorderRadius.all(Radius.circular(StRadius.lg)),
        border: Border.all(
          color: green ? palette.jadeBorder : palette.lanternBorder,
          width: 1,
        ),
        boxShadow: green ? palette.jadeShadows : palette.lanternShadows,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: StColors.accentTint,
                  borderRadius: BorderRadius.circular(StRadius.icon),
                ),
                child: Icon(
                  green
                      ? Icons.verified_user_outlined
                      : Icons.wb_incandescent_outlined,
                  color: StColors.accentText,
                  size: 18,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      green
                          ? '绿钥匙 · 已上弦'
                          : state == rust.KeyState.suspended
                          ? '钥匙 · 已暂停'
                          : state == rust.KeyState.revoked
                          ? '钥匙 · 已吊销'
                          : '红钥匙 · 未验证',
                      style: StType.rowTitle.copyWith(color: foreground),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      green ? '已通过声纹与审计核验' : '身份未确认，授权入口关闭',
                      style: StType.caption,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            green
                ? '已通过声纹与审计核验；Gate / Port 可消费本人确认令牌。'
                : state == rust.KeyState.suspended
                ? '核心返回：钥匙已暂停，授权入口关闭。'
                : state == rust.KeyState.revoked
                ? '核心返回：钥匙已吊销，授权入口关闭。'
                : '红钥匙悬顶。身份未确认，授权入口关闭。',
            style: StType.body.copyWith(color: StColors.mutedForeground),
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.all(Radius.circular(3)),
            child: LinearProgressIndicator(
              value: (round / 5).clamp(0, 1),
              minHeight: 6,
              color: green ? palette.jadeProgress : palette.lanternProgress,
              backgroundColor: green ? palette.jadeTrack : palette.lanternTrack,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '采样 $round / 5 轮',
            style: StType.caption,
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
  Widget build(BuildContext context) => StCard(
    padding: const EdgeInsets.all(14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: StType.groupLabel),
        const SizedBox(height: 6),
        Text(value, style: StType.rowTitle),
      ],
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
      padding: const EdgeInsets.fromLTRB(
        StSpace.page,
        8,
        StSpace.page,
        16,
      ),
      children: [
        const Text('系统设置', style: StType.display),
        const SizedBox(height: 2),
        const Text('高级安全配置与系统管理', style: StType.subtitle),
        const SizedBox(height: 0),
        const Text('只调参数，不触碰本人确认令牌。', style: StType.caption),
        const SizedBox(height: 8),
        StCard(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: StSpace.cardPad),
                child: Text('密码设置', style: StType.groupLabel),
              ),
              const SizedBox(height: 4),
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
            ],
          ),
        ),
        const SizedBox(height: 8),
        StCard(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: StSpace.cardPad),
                child: Text('语音验证', style: StType.groupLabel),
              ),
              const SizedBox(height: 4),
              _ReadOnlySetting(label: '模型端点', value: _settings.modelEndpoint),
              const Divider(height: 1),
              _ReadOnlySetting(label: '哈希参数', value: _settings.hashParams),
            ],
          ),
        ),
        const SizedBox(height: 8),
        _GateVoiceLockLink(
          onTap: widget.onOpenGateLock,
          controller: widget.voiceLockController,
        ),
        const SizedBox(height: 8),
        if (_status != null) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_status!, style: StType.caption),
          ),
        ],
        StPrimaryButton(
          key: const ValueKey('save-settings-button'),
          label: _saving ? '保存中…' : '保存设置',
          onPressed: _loading || _saving || _settingsPath == null ? null : _save,
        ),
        const SizedBox(height: StSpace.gap),
        StSecondaryButton(
          key: const ValueKey('verify-voiceprint-button'),
          label: 'verify voiceprint',
          onPressed: widget.onOpenGateLock,
        ),
        const SizedBox(height: 8),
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
        StSpace.cardPad,
        4,
        StSpace.cardPad,
        0,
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
        horizontal: StSpace.cardPad,
        vertical: 6,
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
    return StCard(
      key: const ValueKey('setting-gate-voice-lock-link'),
      padding: EdgeInsets.zero,
      onTap: widget.onTap,
      child: StStatusRow(
        icon: Icons.lock_outline_rounded,
        title: 'Gate 声音锁',
        subtitle: state,
        subtitleKey: const ValueKey('setting-gate-voice-lock-state'),
        onTap: widget.onTap,
      ),
    );
  }
}


/// Prompts an unauthenticated visitor to sign in; the other three tabs stay
/// disabled until an account is bound to this installation.
class _SignInBanner extends StatelessWidget {
  const _SignInBanner({required this.onSignIn});

  final Future<void> Function()? onSignIn;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: StCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('尚未登录', style: StType.title),
            const SizedBox(height: 6),
            const Text(
              '登录后可用 Gate 声音锁、Port 读码和设置。未登录时仅可查看 Control 状态。',
              style: StType.caption,
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: StPrimaryButton(
                label: '登录账户',
                onPressed: onSignIn,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shows the signed-in account and offers sign-out.
class _AccountRow extends StatelessWidget {
  const _AccountRow({required this.email, required this.onSignOut});

  final String? email;
  final Future<void> Function()? onSignOut;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          const Icon(Icons.verified_user_outlined, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              email ?? '已登录',
              style: StType.caption,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: onSignOut == null ? null : () => onSignOut!.call(),
            child: const Text('退出登录'),
          ),
        ],
      ),
    );
  }
}
