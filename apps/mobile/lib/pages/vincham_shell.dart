import 'package:material_ui/material_ui.dart';

import '../account/account_identity.dart';
import '../bridge/generated/key_state.dart' as rust;
import '../bridge/generated/gate.dart';
import '../bridge/generated/totp_vault.dart';
import '../bridge/st_bridge.dart';
import '../components/field_monitor_card.dart';
import '../design/soundtitle_tokens.dart';
import '../services/field_monitor_service.dart';
import '../design/vincham_theme.dart';
import '../gate/gate_tab.dart';
import '../gate/mcp_bridge.dart';
import '../gate_lock/voice_lock_speech.dart';
import '../overlay/link_status.dart';
import '../overlay/overlay_channel.dart';
import '../overlay/overlay_channel_client.dart';
import '../overlay/overlay_profile_store.dart';
import '../platform/settings_store.dart';
import '../port/mic_occupancy.dart';
import '../port/port_page.dart';
import '../services/gate_hub_client.dart';
import '../services/vincham_voice_api.dart';
import '../voiceprint/voiceprint_sample_library.dart';
import 'gate_page.dart';
import 'vincham_keys.dart';

/// Four-tab Vin-Cham shell: Control / Gate / Port / Setting.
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
    this.gateHub,
    this.gateMicProvider,
    this.gatePollInterval = const Duration(seconds: 4),
    this.voiceLockController,
    this.accountLoader,
    this.speech,
    this.overlayChannel,
    this.profileStore,
    this.semanticPasswordSaver,
    this.voiceprintLibrary,
    this.fieldMonitorService,
    this.listen,
    this.portTargetsLoader,
    this.portAuthFetcher,
    this.portOnOpenUrl,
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

  /// Optional Gate Hub client for the Gate tab (tests).
  final GateHubClient? gateHub;

  /// Optional mic occupancy provider for the Gate tab (tests).
  final MicOccupancyProvider? gateMicProvider;

  /// Gate Hub polling interval; [Duration.zero] disables polling (tests).
  final Duration gatePollInterval;

  /// Optional voice lock controller (kept for compatibility with callers).
  final Object? voiceLockController;

  /// SoundTitle account identity loader (login status on Control).
  final Future<AccountIdentity?> Function()? accountLoader;

  /// Speech capture used by Setting (语义密码 / 麦克风语义录入 / 听音测试).
  final VoiceLockSpeech? speech;

  /// Overlay transport channel + profile store (link status / device list).
  final OverlayChannel? overlayChannel;
  final OverlayProfileStore? profileStore;

  /// Saves the semantic password; defaults to [StBridge.updateSemanticPassword].
  final Future<void> Function(String password)? semanticPasswordSaver;

  /// Voiceprint sample library writer; defaults to the shared Port backend one.
  final VoiceprintSampleLibrary? voiceprintLibrary;

  /// Optional field monitor service injection for tests.
  final FieldMonitorService? fieldMonitorService;

  /// Speech-to-text for voice commands (tests).
  final Future<String?> Function()? listen;

  /// Port authorization targets / browser authenticator fetch / jump opener.
  final Future<List<PortAuthTarget>> Function()? portTargetsLoader;
  final PortAuthFetcher? portAuthFetcher;
  final Future<bool> Function(String url)? portOnOpenUrl;

  @override
  State<VinChamShell> createState() => _VinChamShellState();
}

class _VinChamShellState extends State<VinChamShell> {
  static const int _gateTabIndex = 1;

  int _tab = Uri.base.path.startsWith('/port-app') ? _gateTabIndex : 0;
  VinChamSkin _skin = VinChamSkin.porcelainRedwood;
  AccountIdentity? _account;
  bool _accountLoaded = false;

  @override
  void initState() {
    super.initState();
    _loadAccount();
  }

  Future<void> _loadAccount() async {
    final loader = widget.accountLoader;
    AccountIdentity? identity;
    if (loader != null) {
      try {
        identity = await loader();
      } on Object {
        identity = null;
      }
    }
    if (!mounted) return;
    setState(() {
      _account = identity;
      _accountLoaded = true;
    });
  }

  bool get _loggedIn => _account != null;

  Future<void> _openLogin() async {
    await Navigator.of(context).pushNamed('/account');
    await _loadAccount();
  }

  @override
  Widget build(BuildContext context) {
    final palette = vinChamPaletteFor(_skin);
    final body = switch (_tab) {
      0 => _ControlTab(
        widget: widget,
        palette: palette,
        statusLoader: widget.voiceStatusLoader,
        account: _account,
        accountLoaded: _accountLoaded,
        loggedIn: _loggedIn,
        onOpenLogin: _openLogin,
      ),
      1 => GateTab(
        hub: widget.gateHub,
        micProvider: widget.gateMicProvider,
        pollInterval: widget.gatePollInterval,
        listen: widget.listen,
        speech: widget.speech,
        voiceprintLibrary: widget.voiceprintLibrary,
        enabled: _loggedIn,
        overlayChannel: widget.overlayChannel,
        profileStore: widget.profileStore,
      ),
      2 => PortPage(
        totpAccountsLoader: widget.totpAccountsLoader,
        targetsLoader: widget.portTargetsLoader,
        authFetcher: widget.portAuthFetcher,
        speech: widget.speech,
        onOpenUrl: widget.portOnOpenUrl,
      ),
      _ => _SettingTab(
        settingsPath: widget.settingsPath,
        initialSettings: widget.initialSettings,
        settingsSaver: widget.settingsSaver,
        loggedIn: _loggedIn,
        speech: widget.speech,
        overlayChannel: widget.overlayChannel,
        profileStore: widget.profileStore,
        semanticPasswordSaver: widget.semanticPasswordSaver,
        voiceprintLibrary: widget.voiceprintLibrary,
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
    required this.account,
    required this.accountLoaded,
    required this.loggedIn,
    required this.onOpenLogin,
  });
  final VinChamShell widget;
  final VinChamPalette palette;
  final Future<Map<String, dynamic>?> Function()? statusLoader;
  final AccountIdentity? account;
  final bool accountLoaded;
  final bool loggedIn;
  final VoidCallback onOpenLogin;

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

  String get _loginText {
    if (!widget.accountLoaded) return '查询中…';
    final a = widget.account;
    if (a == null) return '未登录';
    return a.email == null ? '已登录 · ${a.subject}' : '已登录 · ${a.email}';
  }

  String get _voiceprintText {
    final vs = _voiceState;
    if (vs == null) return _loaded ? '未接通' : '查询中…';
    if (vs['identity_registered'] == true) return '已登记';
    return '未登记';
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final state = widget.widget.keyState;
    final green = state == rust.KeyState.greenActive;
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
                const Text('身份中枢', style: StType.display),
              ],
            ),
            TourbillonRing(round: green ? 5 : 0),
          ],
        ),
        const SizedBox(height: StSpace.sm),
        Card(
          key: const ValueKey('control-login-card'),
          child: ListTile(
            key: const ValueKey('control-login-entry'),
            leading: const Icon(Icons.account_circle_outlined),
            title: const Text('SoundTitle 登录'),
            subtitle: Text(
              _loginText,
              key: const ValueKey('control-login-state'),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: widget.onOpenLogin,
          ),
        ),
        const SizedBox(height: StSpace.sm),
        Card(
          key: const ValueKey('control-voiceprint-card'),
          child: ListTile(
            leading: const Icon(Icons.graphic_eq_rounded),
            title: const Text('声纹状态'),
            subtitle: Text(
              _voiceprintText,
              key: const ValueKey('control-voiceprint-state'),
            ),
          ),
        ),
        const SizedBox(height: StSpace.sm),
        Card(
          key: const ValueKey('control-mcp-bridge'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Gate MCP 桥接', style: StType.title),
                const SizedBox(height: StSpace.sm),
                McpBridgeControls(
                  hub: widget.widget.gateHub,
                  micProvider: widget.widget.gateMicProvider,
                  listen: widget.widget.listen,
                  speech: widget.widget.speech,
                  voiceprintLibrary: widget.widget.voiceprintLibrary,
                  enabled: widget.loggedIn,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.sm),
        LinkStatusCard(
          channel: widget.widget.overlayChannel,
          profileStore: widget.widget.profileStore,
        ),
        if (!widget.widget.auditValid)
          const Padding(
            padding: EdgeInsets.only(top: StSpace.sm),
            child: Text('审计链校验未通过：授权保持关闭。', style: StType.caption),
          ),
      ],
    );
  }
}

class _SettingTab extends StatefulWidget {
  const _SettingTab({
    this.settingsPath,
    this.initialSettings,
    this.settingsSaver,
    this.loggedIn = false,
    this.speech,
    this.overlayChannel,
    this.profileStore,
    this.semanticPasswordSaver,
    this.voiceprintLibrary,
    this.fieldMonitorService,
  });

  final String? settingsPath;
  final VoiceSettings? initialSettings;
  final Future<void> Function(String path, VoiceSettings settings)?
  settingsSaver;
  final bool loggedIn;
  final VoiceLockSpeech? speech;
  final OverlayChannel? overlayChannel;
  final OverlayProfileStore? profileStore;
  final Future<void> Function(String password)? semanticPasswordSaver;
  final VoiceprintSampleLibrary? voiceprintLibrary;
  final FieldMonitorService? fieldMonitorService;

  @override
  State<_SettingTab> createState() => _SettingTabState();
}

class _SettingTabState extends State<_SettingTab> {
  late final VoiceLockSpeech _speech =
      widget.speech ?? const PlatformVoiceLockSpeech();
  late final VoiceprintSampleLibrary _library =
      widget.voiceprintLibrary ?? voiceprintSampleLibrary;

  VoiceSettings _settings = VoiceSettings.defaults;
  String? _settingsPath;
  bool _loading = true;
  bool _saving = false;
  String? _status;

  final _semanticController = TextEditingController();
  String? _semanticStatus;
  bool _semanticBusy = false;
  String? _enrolledPhrase;
  String? _micSemanticStatus;
  String? _listenTestStatus;
  bool _voiceBusy = false;

  List<OverlayDeviceSummary>? _devices;
  String? _devicesError;
  bool _devicesLoaded = false;

  @override
  void initState() {
    super.initState();
    final seed = widget.initialSettings;
    if (seed != null) {
      _settings = seed;
      _settingsPath = widget.settingsPath;
      _loading = false;
    } else {
      _load();
    }
    _loadDevices();
  }

  @override
  void dispose() {
    _semanticController.dispose();
    super.dispose();
  }

  Future<void> _loadDevices() async {
    final store = widget.profileStore ?? const FileOverlayProfileStore();
    final channel = widget.overlayChannel ?? MethodChannelOverlay();
    try {
      final profile = await store.read();
      if (!mounted) return;
      if (profile == null) {
        setState(() {
          _devicesError = '未配置传输服务 profile（${store.description}）';
          _devicesLoaded = true;
        });
        return;
      }
      final result = await channel.overlayProfiles(profile.profileId);
      if (!mounted) return;
      setState(() {
        _devices = result.devices;
        _devicesLoaded = true;
        _devicesError = result.devices == null
            ? (result.message.isNotEmpty
                  ? result.message
                  : (result.channelAvailable
                        ? '设备列表未上报（${result.code}）'
                        : '传输服务通道不可用：${result.message}'))
            : null;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _devicesLoaded = true;
        _devicesError = '设备列表读取失败：$e';
      });
    }
  }

  Future<String?> _resolveSettingsPath() async {
    final override = widget.settingsPath;
    if (override != null) return override;
    return null;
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

  /// Captures one spoken input. Returns the transcript (or null).
  Future<SpokenAttempt?> _capture() async {
    if (_voiceBusy) return null;
    setState(() => _voiceBusy = true);
    SpokenAttempt attempt;
    try {
      attempt = await _speech.capture();
    } on Object catch (e) {
      attempt = SpokenAttempt(sttAvailable: false, message: '语音识别失败：$e');
    }
    if (!mounted) return null;
    setState(() => _voiceBusy = false);
    return attempt;
  }

  /// After a successful voice input, store the utterance in the voiceprint
  /// library. Only called on success; failures are never stored.
  Future<String> _storeSample(
    SpokenAttempt attempt,
    String transcript,
    VoiceprintSampleSource source,
  ) async {
    final result = await _library.store(
      wavBytes: attempt.wavBytes,
      transcript: transcript,
      source: source,
    );
    return result.message;
  }

  Future<void> _saveSemanticPassword() async {
    final value = _semanticController.text.trim();
    if (value.isEmpty) {
      setState(() => _semanticStatus = '请输入语义密码');
      return;
    }
    if (_semanticBusy) return;
    setState(() {
      _semanticBusy = true;
      _semanticStatus = '正在保存语义密码…';
    });
    try {
      final saver = widget.semanticPasswordSaver ?? StBridge.updateSemanticPassword;
      await saver(value);
      if (!mounted) return;
      setState(() {
        _semanticBusy = false;
        _enrolledPhrase = value;
        _semanticStatus = '语义密码已保存';
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _semanticBusy = false;
        _semanticStatus = '语义密码保存失败：$e';
      });
    }
  }

  /// 语义密码录入：语音输入 → 保存语义密码；成功后写入声纹库。
  Future<void> _voiceSemanticPassword() async {
    final attempt = await _capture();
    if (attempt == null || !mounted) return;
    if (!attempt.sttAvailable) {
      setState(
        () => _semanticStatus = attempt.message.isEmpty
            ? '此平台无法识别语音'
            : attempt.message,
      );
      return;
    }
    final text = attempt.transcript?.trim() ?? '';
    if (text.isEmpty) {
      setState(() => _semanticStatus = '没有听清，请重试');
      return;
    }
    _semanticController.text = text;
    setState(() => _semanticStatus = '已识别：「$text」，正在保存…');
    try {
      final saver = widget.semanticPasswordSaver ?? StBridge.updateSemanticPassword;
      await saver(text);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _semanticStatus = '语义密码保存失败：$e');
      return;
    }
    final sampleMsg = await _storeSample(
      attempt,
      text,
      VoiceprintSampleSource.semanticPassword,
    );
    if (!mounted) return;
    setState(() {
      _enrolledPhrase = text;
      _semanticStatus = '语义密码已保存；$sampleMsg';
    });
  }

  /// 麦克风语义录入：语音录入一句语义密码；成功后写入声纹库。
  Future<void> _voiceMicSemantic() async {
    final attempt = await _capture();
    if (attempt == null || !mounted) return;
    if (!attempt.sttAvailable) {
      setState(
        () => _micSemanticStatus = attempt.message.isEmpty
            ? '此平台无法识别语音'
            : attempt.message,
      );
      return;
    }
    final text = attempt.transcript?.trim() ?? '';
    if (text.isEmpty) {
      setState(() => _micSemanticStatus = '没有听清，请重试');
      return;
    }
    final sampleMsg = await _storeSample(
      attempt,
      text,
      VoiceprintSampleSource.micSemantic,
    );
    if (!mounted) return;
    setState(() {
      _enrolledPhrase = text;
      _micSemanticStatus = '已录入：「$text」；$sampleMsg';
    });
  }

  /// 听音测试：读出已录入的语义密码；比对通过后写入声纹库。
  Future<void> _listeningTest() async {
    final expected = _enrolledPhrase;
    if (expected == null || expected.isEmpty) {
      setState(() => _listenTestStatus = '尚未录入语义密码，无法听音测试');
      return;
    }
    final attempt = await _capture();
    if (attempt == null || !mounted) return;
    if (!attempt.sttAvailable) {
      setState(
        () => _listenTestStatus = attempt.message.isEmpty
            ? '此平台无法识别语音'
            : attempt.message,
      );
      return;
    }
    final heard = attempt.transcript?.trim() ?? '';
    if (heard.isEmpty) {
      setState(() => _listenTestStatus = '没有听清，请重试');
      return;
    }
    if (heard != expected) {
      setState(() => _listenTestStatus = '听音测试未通过：听到「$heard」与录入不一致');
      return;
    }
    final sampleMsg = await _storeSample(
      attempt,
      heard,
      VoiceprintSampleSource.listeningTest,
    );
    if (!mounted) return;
    setState(() => _listenTestStatus = '听音测试通过；$sampleMsg');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final devices = _devices;
    return ListView(
      padding: const EdgeInsets.all(StSpace.md),
      children: [
        const Text('Setting', style: StType.display),
        const SizedBox(height: StSpace.sm),
        const Text('语义密码 · 麦克风语义 · 锁范围 · 设备列表', style: StType.caption),
        const SizedBox(height: StSpace.md),
        const SizedBox(height: StSpace.md),
        Card(
          key: const ValueKey('setting-semantic-password'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('语义密码录入', style: StType.title),
                const SizedBox(height: StSpace.sm),
                TextField(
                  key: const ValueKey('semantic-password-field'),
                  controller: _semanticController,
                  enabled: widget.loggedIn && !_semanticBusy,
                  decoration: const InputDecoration(
                    labelText: '语义密码',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: StSpace.sm),
                Wrap(
                  spacing: StSpace.sm,
                  runSpacing: StSpace.xs,
                  children: [
                    FilledButton(
                      key: const ValueKey('semantic-password-save'),
                      onPressed: widget.loggedIn && !_semanticBusy
                          ? _saveSemanticPassword
                          : null,
                      child: Text(_semanticBusy ? '保存中…' : '保存语义密码'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('semantic-password-voice'),
                      onPressed: widget.loggedIn && !_semanticBusy && !_voiceBusy
                          ? _voiceSemanticPassword
                          : null,
                      icon: const Icon(Icons.mic_none_rounded, size: 18),
                      label: const Text('语音输入'),
                    ),
                  ],
                ),
                if (!widget.loggedIn)
                  Padding(
                    padding: const EdgeInsets.only(top: StSpace.xs),
                    child: const Text('未登录：只读，录入已禁用。', style: StType.caption),
                  ),
                if (_semanticStatus != null)
                  Padding(
                    padding: const EdgeInsets.only(top: StSpace.xs),
                    child: Text(
                      _semanticStatus!,
                      key: const ValueKey('semantic-password-status'),
                      style: StType.caption,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          key: const ValueKey('setting-mic-semantic'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('麦克风语义录入', style: StType.title),
                const SizedBox(height: StSpace.sm),
                Wrap(
                  spacing: StSpace.sm,
                  runSpacing: StSpace.xs,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('mic-semantic-voice'),
                      onPressed: widget.loggedIn && !_voiceBusy
                          ? _voiceMicSemantic
                          : null,
                      icon: const Icon(Icons.mic_rounded, size: 18),
                      label: const Text('语音录入'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('listening-test-button'),
                      onPressed: widget.loggedIn && !_voiceBusy
                          ? _listeningTest
                          : null,
                      icon: const Icon(Icons.hearing_rounded, size: 18),
                      label: const Text('听音测试'),
                    ),
                  ],
                ),
                if (_enrolledPhrase != null)
                  Padding(
                    padding: const EdgeInsets.only(top: StSpace.xs),
                    child: Text(
                      '已录入语义：「$_enrolledPhrase」',
                      key: const ValueKey('enrolled-phrase'),
                      style: StType.caption,
                    ),
                  ),
                if (_micSemanticStatus != null)
                  Padding(
                    padding: const EdgeInsets.only(top: StSpace.xs),
                    child: Text(
                      _micSemanticStatus!,
                      key: const ValueKey('mic-semantic-status'),
                      style: StType.caption,
                    ),
                  ),
                if (_listenTestStatus != null)
                  Padding(
                    padding: const EdgeInsets.only(top: StSpace.xs),
                    child: Text(
                      _listenTestStatus!,
                      key: const ValueKey('listening-test-status'),
                      style: StType.caption,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          key: const ValueKey('setting-lock-scope'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('锁范围', style: StType.title),
                const SizedBox(height: StSpace.sm),
                SegmentedButton<LockScope>(
                  key: const ValueKey('lock-scope-segment'),
                  segments: [
                    for (final s in LockScope.values)
                      ButtonSegment<LockScope>(
                        value: s,
                        label: Text(s.label),
                      ),
                  ],
                  selected: {_settings.lockScope},
                  onSelectionChanged: _loading || !widget.loggedIn
                      ? null
                      : (v) => setState(() {
                          _settings = _settings.copyWith(lockScope: v.first);
                          _status = null;
                        }),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: StSpace.md),
        Card(
          key: const ValueKey('setting-device-list'),
          child: Padding(
            padding: const EdgeInsets.all(StSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('客户已有设备列表（只读）', style: StType.title),
                const SizedBox(height: StSpace.xs),
                if (!_devicesLoaded)
                  const Text('加载中…', style: StType.caption)
                else if (_devicesError != null)
                  Text(
                    _devicesError!,
                    key: const ValueKey('setting-devices-error'),
                    style: StType.caption.copyWith(color: scheme.error),
                  )
                else if (devices == null || devices.isEmpty)
                  const Text(
                    '暂无可显示的设备',
                    key: ValueKey('setting-devices-empty'),
                    style: StType.caption,
                  )
                else
                  for (final d in devices)
                    ListTile(
                      key: ValueKey('setting-device-${d.deviceId}'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: const Icon(Icons.devices_rounded, size: 20),
                      title: Text(d.label, style: StType.body),
                      subtitle: Text(
                        'IP ${d.ipText}${d.online == null ? '' : (d.online! ? ' · 在线' : ' · 离线')}'
                        '${d.revoked ? ' · 已撤销' : ''}',
                        style: StType.caption,
                      ),
                    ),
              ],
            ),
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
        FieldMonitorEntryTile(service: widget.fieldMonitorService),
      ],
    );
  }
}
