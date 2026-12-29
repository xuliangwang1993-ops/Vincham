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
import 'pages/account_login_page.dart';
import 'pages/audit_page.dart';
import 'pages/enroll_page.dart';
import 'bridge/generated/key_state.dart' as ks;
import 'pages/gate_page.dart';
import 'pages/gate_readiness_page.dart';
import 'pages/vincham_shell.dart';
import 'pages/post_process_page.dart';
import 'pages/recordings_page.dart';
import 'pages/settings_page.dart';
import 'pages/totp_page.dart';
import 'pages/port_import_page.dart';
import 'pages/port_verify_page.dart';
import 'pages/totp_policy_page.dart';
import 'port/incoming_verification.dart';
import 'port/port_native_channels.dart';
import 'platform/secure_key_channel.dart';
import 'platform/trusted_capture_channel.dart';
import 'gate_lock/gate_voice_lock_host.dart';
import 'gate_lock/deep_link_lock_queue.dart';
import 'gate_lock/voice_lock_controller.dart';

class SoundTitleApp extends StatefulWidget {
  const SoundTitleApp({super.key});

  @override
  State<SoundTitleApp> createState() => _SoundTitleAppState();
}

class _SoundTitleAppState extends State<SoundTitleApp> {
  late final Future<(rust.KeyStatus, bool)> startup = _start();
  GateReadiness? _gateReadiness;
  TrustedCaptureStatus? _nativeCaptureStatus;
  List<McpAgentRegistration> _mcpAgents = const <McpAgentRegistration>[];
  bool _auditValid = false;
  String accountStoragePath = '';
  bool _lifecycleBusy = false;
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  StreamSubscription<IncomingVerification>? _deepLinkSub;
  late final DeepLinkLockQueue _deepLinkQueue = DeepLinkLockQueue(
    controller: GateVoiceLockController.instance,
    open: _pushIncomingVerify,
  );
  String _deviceId = 'vincham-mobile-device';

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

  /// Deep links are queued while the gate voice lock is locked and opened
  /// after unlock, so the verify page never records underneath the lock.
  void _openIncomingVerify(IncomingVerification incoming) {
    _deepLinkQueue.handle(incoming);
  }

  void _pushIncomingVerify(IncomingVerification incoming) {
    _navigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        builder: (_) => PortVerifyPage(incoming: incoming, deviceId: _deviceId),
      ),
    );
  }

  Future<void> _runLifecycle(Future<rust.KeyStatus> Function() action) async {
    if (_lifecycleBusy) return;
    setState(() => _lifecycleBusy = true);
    try {
      await action();
      final next = await StBridge.getKeyStatus();
      if (!mounted) return;
      // `startup` is the source for the initial page; rebuild with the latest
      // Core status by replacing the future when the lifecycle changes.
      setAudioState(next);
    } on Object catch (error) {
      if (!mounted) return;
      // This State's context sits above MaterialApp, so it has no
      // ScaffoldMessenger ancestor; use the app's messenger key instead.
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

  rust.KeyStatus? _latestStatus;

  Future<(rust.KeyStatus, bool)> _start() async {
    final path = await _prepareCoreStorage();
    accountStoragePath = path;
    final id = await _stableInstallId(path);
    _deviceId = id;
    await StBridge.initialize(storagePath: path, deviceId: id);
    await _unlockTotpVault();
    _gateReadiness = await StBridge.getGateReadiness();
    _nativeCaptureStatus = await TrustedCaptureChannel.getStatus();
    await LocalAgents.autoRegister();
    _mcpAgents = await StBridge.mcpListAgents();
    _auditValid = await StBridge.verifyAuditChain();
    return (await StBridge.getKeyStatus(), await StBridge.verifyAuditChain());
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
      '/enroll': (_) => EnrollPage(
        round: (_latestStatus?.enrollmentRound ?? 0) + 1,
        coreReady: _latestStatus != null,
        auditValid: _auditValid,
        keyState: _latestStatus?.state ?? ks.KeyState.redDayOne,
        readiness: _gateReadiness,
        nativeCaptureStatus: _nativeCaptureStatus,
        onCaptureRound: (phraseId, roundNumber) =>
            TrustedCaptureChannel.captureEnrollmentRound(
              phraseId: phraseId,
              roundNumber: roundNumber,
            ),
        onRoundCompleted: () async {
          final next = await StBridge.getKeyStatus();
          final readiness = await StBridge.getGateReadiness();
          final auditOk = await StBridge.verifyAuditChain();
          if (!mounted) return;
          setState(() {
            _latestStatus = next;
            _gateReadiness = readiness;
            _auditValid = auditOk;
          });
        },
      ),
      '/gate': (_) => GatePage(
        keyState: _latestStatus?.state,
        readiness: _gateReadiness,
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
      ),
      '/gate-readiness': (_) => GateReadinessPage(
        readiness: _gateReadiness,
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
      ),
      '/recordings': (_) => const RecordingsPage(),
      '/post-process': (_) => const PostProcessPage(),
      '/audit': (_) => const AuditPage(),
      '/settings': (_) => const SettingsPage(),
      '/account': (_) => AccountLoginPage(
        onSignedIn: (session) => AccountIdentityStore.write(
          accountStoragePath,
          AccountIdentity(subject: session.subject, email: session.email),
        ),
      ),
      '/totp': (_) => const TotpPage(),
      '/totp-policy': (_) => const TotpPolicyPage(),
      '/port/import': (_) => const PortImportPage(),
      '/port/verify': (_) => PortVerifyPage(
        incoming: IncomingVerification(
          id: 'manual_${DateTime.now().microsecondsSinceEpoch}',
          source: IncomingVerificationSource.voiceReadout,
          receivedAt: DateTime.now(),
        ),
        deviceId: _deviceId,
      ),
    },
    home: FutureBuilder<(rust.KeyStatus, bool)>(
      future: startup,
      builder: (context, snapshot) {
        final status = _latestStatus ?? snapshot.data?.$1;
        final verified = snapshot.data?.$2 == true;
        return VinChamShell(
          keyState: status?.state,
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
          accountLoader: () => AccountIdentityStore.read(accountStoragePath),
          onSuspendKey: () => _runLifecycle(StBridge.suspendKey),
          onRevokeKey: () => _runLifecycle(StBridge.revokeKey),
        );
      },
    ),
  );
}
