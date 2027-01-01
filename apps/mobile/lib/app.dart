import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'platform/local_fs.dart';
import 'platform/support_dir.dart';

import 'bridge/generated/error.dart' as rust_error;
import 'bridge/st_bridge.dart';
import 'bridge/generated/key_state.dart' as rust;
import 'bridge/generated/gate.dart';
import 'bridge/generated/mcp_hub.dart';
import 'account/account_identity.dart';
import 'platform/local_agents.dart';
import 'design/soundtitle_theme.dart';
import 'pages/vincham_shell.dart';
import 'pages/account_login_page.dart';
import 'gate/gate_agent_info.dart';
import 'platform/secure_key_channel.dart';
import 'platform/trusted_capture_channel.dart';
import 'gate_lock/gate_voice_lock_host.dart';
import 'gate_lock/deep_link_lock_queue.dart';
import 'gate_lock/voice_lock_controller.dart';
import 'port/incoming_verification.dart';
import 'port/port_native_channels.dart';

class SoundTitleApp extends StatefulWidget {
  const SoundTitleApp({super.key});

  @override
  State<SoundTitleApp> createState() => _SoundTitleAppState();
}

class _SoundTitleAppState extends State<SoundTitleApp> {
  late final Future<(rust.KeyStatus, bool)> startup = _start();
  GateReadiness? _gateReadiness;
  List<McpAgentRegistration> _mcpAgents = const <McpAgentRegistration>[];
  bool _auditValid = false;
  bool _ssoAuthenticated = false;
  AccountIdentity? _account;
  String accountStoragePath = '';
  bool _lifecycleBusy = false;
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  StreamSubscription<IncomingVerification>? _deepLinkSub;
  late final DeepLinkLockQueue _deepLinkQueue = DeepLinkLockQueue(
    controller: GateVoiceLockController.instance,
    open: _onDeepLinkReady,
  );
  rust.KeyStatus? _latestStatus;

  @override
  void initState() {
    super.initState();
    _initPortDeepLinks();
  }

  @override
  void dispose() {
    _deepLinkSub?.cancel();
    _deepLinkQueue.dispose();
    super.dispose();
  }

  Future<void> _initPortDeepLinks() async {
    _deepLinkSub = PortNativeChannels.incomingStream.listen(
      _openIncomingVerify,
    );
    final initial = await PortNativeChannels.initializeDeepLinks();
    if (initial != null && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _openIncomingVerify(initial);
      });
    }
  }

  void _openIncomingVerify(IncomingVerification incoming) {
    _deepLinkQueue.handle(incoming);
  }

  void _onDeepLinkReady(IncomingVerification incoming) {
    if (!_ssoAuthenticated) {
      // Only unauthenticated or expired SSO sessions are blocked at Control.
      // Red/Yellow/Green key colors still allow entering all four pages.
      _navigatorKey.currentState?.pushNamedAndRemoveUntil(
        '/control',
        (_) => false,
      );
      return;
    }
    _navigatorKey.currentState?.pushNamed('/port');
  }

  /// Opens the SoundTitle account portal and persists the signed-in identity.
  Future<void> _signIn() async {
    final nav = _navigatorKey.currentState;
    if (nav == null) return;
    final session = await nav.push<AccountSession>(
      MaterialPageRoute(
        builder: (_) => AccountLoginPage(
          showVoiceWorkbench: false,
          onSignedIn: (session) async {
            if (accountStoragePath.isEmpty) return;
            await AccountIdentityStore.write(
              accountStoragePath,
              AccountIdentity(
                subject: session.subject,
                email: session.email,
              ),
            );
          },
        ),
      ),
    );
    if (session == null || !mounted) return;
    if (accountStoragePath.isNotEmpty) {
      final saved = await AccountIdentityStore.read(accountStoragePath);
      setState(() {
        _account = saved ??
            AccountIdentity(
              subject: session.subject,
              email: session.email,
            );
        _ssoAuthenticated = true;
      });
    }
  }

  Future<void> _signOut() async {
    if (accountStoragePath.isNotEmpty) {
      await AccountIdentityStore.clear(accountStoragePath);
    }
    if (!mounted) return;
    setState(() {
      _account = null;
      _ssoAuthenticated = false;
    });
  }

  Future<void> _runLifecycle(Future<rust.KeyStatus> Function() action) async {
    if (_lifecycleBusy) return;
    setState(() => _lifecycleBusy = true);
    try {
      await action();
      final next = await StBridge.getKeyStatus();
      if (!mounted) return;
      setAudioState(next);
    } on Object catch (error) {
      if (!mounted) return;
      _messengerKey.currentState?.showSnackBar(
        SnackBar(
          content: Text(
            '钥匙操作失败：${error is rust_error.SoundTitleError ? error.message : error}',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _lifecycleBusy = false);
    }
  }

  void setAudioState(rust.KeyStatus status) {
    _latestStatus = status;
    setState(() {});
  }

  Future<(rust.KeyStatus, bool)> _start() async {
    final path = await _prepareCoreStorage();
    accountStoragePath = path;
    final saved = await AccountIdentityStore.read(path);
    if (saved != null) {
      _account = saved;
      _ssoAuthenticated = true;
    }
    final id = await _stableInstallId(path);
    await StBridge.initialize(storagePath: path, deviceId: id);
    await _unlockTotpVault();
    _gateReadiness = await StBridge.getGateReadiness();
    await TrustedCaptureChannel.getStatus();
    await LocalAgents.autoRegister();
    _mcpAgents = await StBridge.mcpListAgents();
    _auditValid = await StBridge.verifyAuditChain();
    final status = await StBridge.getKeyStatus();
    _latestStatus = status;
    return (status, _auditValid);
  }

  Future<void> _unlockTotpVault() async {
    final deviceKey = await SecureKeyChannel.vaultKey();
    if (deviceKey == null) return;
    try {
      await StBridge.openTotpVault(deviceKey);
    } on Object catch (_) {
      // Vault stays closed; one-time codes remain unavailable.
    }
  }

  Future<String> _prepareCoreStorage() async {
    final support = await applicationSupportPath();
    final root = '$support/soundtitle';
    await LocalFs.createDirectory(root);
    return root;
  }

  Future<String> _stableInstallId(String storagePath) async {
    final account = await AccountIdentityStore.read(storagePath);
    if (account != null) return account.subject;
    final file = '$storagePath/device-id';
    if (await LocalFs.exists(file)) {
      final id = await LocalFs.readAsString(file);
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
        throw StateError('Invalid installation ID');
      }
      return id;
    }
    if (await LocalFs.exists('$storagePath/soundtitle_audit.sqlite3')) {
      throw StateError('Missing installation ID');
    }
    final random = Random.secure();
    final generated = List<int>.generate(
      16,
      (_) => random.nextInt(256),
    ).map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    await LocalFs.createExclusive(file);
    await LocalFs.writeAsString(file, generated);
    return generated;
  }

  Widget _buildShell(int initialTab) => FutureBuilder<(rust.KeyStatus, bool)>(
    future: startup,
    builder: (context, snapshot) {
      final status = _latestStatus ?? snapshot.data?.$1;
      final verified = snapshot.data?.$2 == true;
      return VinChamShell(
        initialTab: initialTab,
        keyState: status?.state,
        ssoAuthenticated: _ssoAuthenticated,
        requiredRounds: status?.requiredRounds,
        accountEmail: _account?.email,
        onSignIn: _signIn,
        onSignOut: _signOut,
        gateReadiness: _gateReadiness,
        agents: [
          for (final a in _mcpAgents)
            GateAgentInfo(
              agentId: a.agentId,
              displayName: a.displayName,
              transport: a.transport,
              online: a.online,
              micHandoff: a.micHandoff,
            ),
        ],
        auditValid: verified,
        onSuspendKey: () => _runLifecycle(StBridge.suspendKey),
        onRevokeKey: () => _runLifecycle(StBridge.revokeKey),
      );
    },
  );

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: _navigatorKey,
    scaffoldMessengerKey: _messengerKey,
    title: 'SoundTitle',
    debugShowCheckedModeBanner: false,
    theme: buildSoundTitleTheme(),
    builder: (context, child) =>
        GateVoiceLockHost(child: child ?? const SizedBox.shrink()),
    routes: {
      '/control': (_) => _buildShell(0),
      '/gate': (_) => _buildShell(1),
      '/port': (_) => _buildShell(2),
      '/settings': (_) => _buildShell(3),
    },
    home: _buildShell(0),
  );
}
