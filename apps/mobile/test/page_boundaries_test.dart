import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/account/account_identity.dart';
import 'package:soundtitle/bridge/generated/totp_vault.dart';
import 'package:soundtitle/gate_lock/voice_lock_speech.dart';
import 'package:soundtitle/overlay/overlay_channel.dart';
import 'package:soundtitle/overlay/overlay_channel_client.dart';
import 'package:soundtitle/overlay/overlay_profile_store.dart';
import 'package:soundtitle/pages/vincham_shell.dart';
import 'package:soundtitle/port/mic_occupancy.dart';
import 'package:soundtitle/port/port_page.dart';
import 'package:soundtitle/port/port_session_store.dart';
import 'package:soundtitle/services/gate_hub_client.dart';
import 'package:soundtitle/voiceprint/voiceprint_sample_library.dart';

http.Response _json(Object body, [int code = 200]) => http.Response(
  jsonEncode(body),
  code,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// Minimal Gate Hub fake: mic state, apps and catalog.
GateHubClient fakeHub({int status = 200}) => GateHubClient(
  baseUri: Uri.parse('https://omb.x-connect.ai/port-app/hub/'),
  client: MockClient((req) async {
    if (status != 200) {
      return http.Response('<html>401 Authorization Required</html>', status);
    }
    final path = req.url.path.replaceFirst('/port-app/hub/', '');
    switch (path) {
      case 'api/mic':
        return _json({
          'ok': true,
          'holder': {'id': 'vincham', 'name': 'Vin-Cham', 'updated_at': ''},
          'candidates': [
            {
              'id': 'true-spectral',
              'name': 'True Spectral',
              'kind': 'app',
              'status': 'connected',
              'last_heartbeat': '',
            },
          ],
        });
      case 'api/apps':
        return _json({
          'ok': true,
          'apps': [
            {
              'id': 'true-spectral',
              'name': 'True Spectral',
              'kind': 'app',
              'url': 'https://levo.technology/truespectral/',
              'mic_capable': true,
              'status': 'connected',
              'online': true,
              'last_error': '',
              'last_heartbeat': '2026-12-28T22:42:44Z',
            },
          ],
        });
      case 'api/catalog':
        return _json({
          'ok': true,
          'services': [
            {
              'id': 'omx-supabase',
              'name': 'supabase',
              'kind': 'mcp',
              'category': 'MCP',
              'url': 'https://omb.x-connect.ai/omx/supabase/mcp',
              'connected': false,
            },
          ],
        });
    }
    return _json({'ok': false}, 404);
  }),
);

class FakeOverlayChannel implements OverlayChannel {
  FakeOverlayChannel({this.result});

  OverlayChannelResult? result;

  OverlayChannelResult get _r =>
      result ??
      const OverlayChannelResult(
        state: OverlayConnectionState.disconnected,
        ok: true,
        configured: true,
      );

  @override
  Future<OverlayChannelResult> connect(String profileId) async => _r;

  @override
  Future<OverlayChannelResult> disconnect() async => _r;

  @override
  Future<OverlayChannelResult> status() async => _r;

  @override
  Future<OverlayChannelResult> provision(String profileId) async => _r;

  @override
  Future<OverlayChannelResult> overlayProfiles(String profileId) async =>
      _r;

  @override
  Future<OverlayChannelResult> revokeCurrentProfile(
    String profileId,
    String deviceId,
  ) async => _r;
}

class ScriptedSpeech implements VoiceLockSpeech {
  ScriptedSpeech(this.lines);
  final List<String?> lines;
  int calls = 0;

  @override
  String get description => 'scripted';

  @override
  Future<SpokenAttempt> capture({String lang = 'zh-CN'}) async {
    final t = lines[calls < lines.length ? calls : lines.length - 1];
    calls++;
    return SpokenAttempt(
      transcript: t,
      wavBytes: Uint8List.fromList([1, 2, 3, 4]),
    );
  }
}

class RecordingLibrary implements VoiceprintSampleLibrary {
  final stored = <(VoiceprintSampleSource, String)>[];

  @override
  Future<VoiceprintSampleResult> store({
    required Uint8List? wavBytes,
    required String transcript,
    required VoiceprintSampleSource source,
  }) async {
    stored.add((source, transcript));
    return VoiceprintSampleResult.storedOk();
  }
}

Future<void> pumpShell(
  WidgetTester tester, {
  GateHubClient? hub,
  bool loggedIn = true,
  OverlayChannel? channel,
  VoiceLockSpeech? speech,
  VoiceprintSampleLibrary? library,
  Future<void> Function(String)? semanticSaver,
  List<PortAuthTarget>? portTargets,
  PortAuthFetcher? authFetcher,
  Future<bool> Function(String)? onOpenUrl,
}) async {
  tester.view.physicalSize = const Size(480, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final client = hub ?? fakeHub();
  await tester.pumpWidget(
    MaterialApp(
      routes: {
        '/account': (_) => const Scaffold(body: Text('account route')),
      },
      home: VinChamShell(
        keyState: null,
        gateReadiness: null,
        agents: const [],
        auditValid: true,
        initialSettings: null,
        gateHub: client,
        gateMicProvider: HubMicOccupancyProvider(client),
        gatePollInterval: Duration.zero,
        accountLoader: () async => loggedIn
            ? const AccountIdentity(subject: 'subj-1', email: 'a@example.com')
            : null,
        speech: speech,
        overlayChannel: channel ?? FakeOverlayChannel(),
        profileStore: MemoryOverlayProfileStore(
          const OverlayProfileConfig(profileId: 'profile-1'),
        ),
        voiceprintLibrary: library,
        semanticPasswordSaver: semanticSaver,
        portTargetsLoader: portTargets == null ? null : () async => portTargets,
        portAuthFetcher: authFetcher,
        portOnOpenUrl: onOpenUrl,
        totpAccountsLoader: () async => const <TotpAccountSummary>[],
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> openTab(WidgetTester tester, String label) async {
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

int selectedTab(WidgetTester tester) =>
    tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;

void main() {
  testWidgets(
    'Control: login entry, voiceprint status, Gate MCP bridge, link status only',
    (tester) async {
      await pumpShell(tester);
      expect(find.byKey(const ValueKey('control-login-entry')), findsOneWidget);
      expect(find.textContaining('已登录'), findsOneWidget);
      expect(find.byKey(const ValueKey('control-voiceprint-card')), findsOneWidget);
      expect(find.byKey(const ValueKey('control-mcp-bridge')), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-target-dropdown')), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-connect-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('port-voice-switch')), findsOneWidget);
      expect(find.byKey(const ValueKey('link-status-card')), findsOneWidget);

      // No stacked buttons from the old Control page.
      expect(find.text('暂停钥匙'), findsNothing);
      expect(find.text('吊销钥匙'), findsNothing);
      expect(find.text('采样条数'), findsNothing);
      expect(find.text('活体得分'), findsNothing);
      expect(find.text('刷脸入口'), findsNothing);
      expect(find.text('声音锁'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('control-login-entry')));
      await tester.pumpAndSettle();
      expect(find.text('account route'), findsOneWidget);
    },
  );

  testWidgets('Control is read-only and disables login-required controls when logged out', (
    tester,
  ) async {
    await pumpShell(tester, loggedIn: false);
    expect(find.text('未登录'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('mcp-connect-button')))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(find.byKey(const ValueKey('port-voice-switch')))
          .onPressed,
      isNull,
    );
  });

  testWidgets(
    'Gate: dropdown has 可连接 MCP / 自定义 MCP / 其他可控麦可跳转设备, connect button, read-only status',
    (tester) async {
      await pumpShell(tester);
      await openTab(tester, 'Gate');

      expect(find.byKey(const ValueKey('gate-tab')), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-target-dropdown')), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-connect-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('port-voice-switch')), findsOneWidget);

      // Read-only status: mic holder, voice state, link state.
      expect(find.byKey(const ValueKey('gate-mic-holder')), findsOneWidget);
      expect(find.byKey(const ValueKey('gate-voice-state')), findsOneWidget);
      expect(find.byKey(const ValueKey('gate-link-state')), findsOneWidget);
      expect(find.text('Vin-Cham'), findsOneWidget);
      expect(find.byKey(const ValueKey('gate-transport-card')), findsOneWidget);
      expect(find.text('信息传输状态'), findsOneWidget);
      expect(find.text('在线设备'), findsOneWidget);

      // No old Gate buttons: no voice-lock form, no manual reclaim, no search.
      expect(find.byKey(const ValueKey('gate-voice-lock-settings')), findsNothing);
      expect(find.byKey(const ValueKey('voice-lock-set')), findsNothing);
      expect(find.byKey(const ValueKey('port-mic-reclaim')), findsNothing);
      expect(find.byKey(const ValueKey('port-provider-search')), findsNothing);
      expect(find.text('收回麦克风'), findsNothing);
      expect(find.text('可连接的服务'), findsNothing);
      expect(find.textContaining('Tailscale'), findsNothing);

      // Dropdown groups.
      await tester.tap(find.byKey(const ValueKey('mcp-target-dropdown')));
      await tester.pumpAndSettle();
      expect(find.textContaining('可连接 MCP · supabase'), findsOneWidget);
      expect(find.textContaining('自定义 MCP'), findsWidgets);
      expect(find.textContaining('其他可控麦可跳转设备'), findsWidgets);
    },
  );

  testWidgets('Gate shows a clear Gate Hub 401 state', (tester) async {
    await pumpShell(tester, hub: fakeHub(status: 401));
    await openTab(tester, 'Gate');
    expect(find.byKey(const ValueKey('port-error')), findsOneWidget);
    expect(find.textContaining('Gate Hub 未连接'), findsWidgets);
    expect(find.textContaining('401'), findsWidgets);
  });

  testWidgets('Port: dropdown + authorize button only, failure stays on Port with reason', (
    tester,
  ) async {
    await pumpShell(tester);
    await openTab(tester, 'Port');

    expect(find.byKey(const ValueKey('port-page')), findsOneWidget);
    expect(find.byKey(const ValueKey('port-auth-dropdown')), findsOneWidget);
    expect(find.byKey(const ValueKey('port-authorize-button')), findsOneWidget);
    // No old Port page content.
    expect(find.text('TOTP 账号'), findsNothing);
    expect(find.text('统一 2FA 核验'), findsNothing);
    expect(find.text('Port 登录'), findsNothing);
    expect(find.byKey(const ValueKey('port-mic-strip')), findsNothing);
    expect(find.byKey(const ValueKey('port-providers')), findsNothing);
  });

  testWidgets('Port authorize: missing browser authenticator backend stays on Port with reason', (
    tester,
  ) async {
    await pumpShell(
      tester,
      portTargets: const [
        PortAuthTarget(id: 'bank', label: '银行登录', returnUrl: 'bank://home'),
      ],
    );
    await openTab(tester, 'Port');
    await tester.tap(find.byKey(const ValueKey('port-auth-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('银行登录').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('port-authorize-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('port-page')), findsOneWidget);
    expect(find.textContaining('浏览器认证器抓取能力尚未接入后端'), findsWidgets);
    expect(find.byKey(const ValueKey('port-auth-reason')), findsOneWidget);
  });

  testWidgets('Port authorize: pass compares read-out with 2FA info and jumps', (
    tester,
  ) async {
    final opened = <String>[];
    await pumpShell(
      tester,
      portTargets: const [
        PortAuthTarget(id: 'bank', label: '银行登录', returnUrl: 'bank://home'),
      ],
      authFetcher: (_) async => const PortAuthFetchResult(
        ok: true,
        authenticators: ['验证码 482913'],
      ),
      speech: ScriptedSpeech(['482913']),
      onOpenUrl: (url) async {
        opened.add(url);
        return true;
      },
    );
    await openTab(tester, 'Port');
    await tester.tap(find.byKey(const ValueKey('port-auth-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('银行登录').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('port-authorize-button')));
    await tester.pumpAndSettle();

    expect(find.text('验证码 482913'), findsOneWidget);
    expect(find.text('读出内容：482913'), findsOneWidget);
    expect(opened, ['bank://home']);
    expect(find.text('已通过，已跳转'), findsOneWidget);
  });

  testWidgets('Port authorize: mismatch stays on Port with the concrete reason', (
    tester,
  ) async {
    await pumpShell(
      tester,
      portTargets: const [
        PortAuthTarget(id: 'bank', label: '银行登录', returnUrl: 'bank://home'),
      ],
      authFetcher: (_) async => const PortAuthFetchResult(
        ok: true,
        authenticators: ['验证码 482913'],
      ),
      speech: ScriptedSpeech(['111111']),
      onOpenUrl: (_) async => true,
    );
    await openTab(tester, 'Port');
    await tester.tap(find.byKey(const ValueKey('port-auth-dropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('银行登录').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('port-authorize-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('port-page')), findsOneWidget);
    expect(find.textContaining('与二次认证信息不一致'), findsWidgets);
  });

  testWidgets('Setting: semantic password, mic semantic, lock scope, read-only devices', (
    tester,
  ) async {
    final saved = <String>[];
    final library = RecordingLibrary();
    await pumpShell(
      tester,
      speech: ScriptedSpeech(['芝麻开门']),
      semanticSaver: (p) async => saved.add(p),
      library: library,
      channel: FakeOverlayChannel(
        result: const OverlayChannelResult(
          state: OverlayConnectionState.connected,
          ok: true,
          configured: true,
          devices: [
            OverlayDeviceSummary(
              deviceId: 'dev-1',
              displayName: 'MacBook',
              virtualIp: '10.0.0.2',
              online: true,
            ),
          ],
        ),
      ),
    );
    await openTab(tester, 'Setting');

    expect(find.text('语义密码录入'), findsOneWidget);
    expect(find.text('麦克风语义录入'), findsOneWidget);
    expect(find.text('锁范围'), findsOneWidget);
    expect(find.text('当前设备'), findsOneWidget);
    expect(find.text('桌面'), findsOneWidget);
    expect(find.text('远程'), findsOneWidget);
    expect(find.text('客户已有设备列表（只读）'), findsOneWidget);
    expect(find.text('MacBook'), findsOneWidget);
    // No old Setting content.
    expect(find.byType(Slider), findsNothing);
    expect(find.text('声纹阈值'), findsNothing);
    expect(find.text('活体阈值'), findsNothing);
    expect(find.text('Gate 声音锁'), findsNothing);
  });

  testWidgets('Gate voice switch: successful command stores a voiceprint sample', (
    tester,
  ) async {
    final library = RecordingLibrary();
    final hub = GateHubClient(
      baseUri: Uri.parse('https://omb.x-connect.ai/port-app/hub/'),
      client: MockClient((req) async {
        final path = req.url.path.replaceFirst('/port-app/hub/', '');
        switch (path) {
          case 'api/mic':
            return _json({
              'ok': true,
              'holder': {'id': 'vincham', 'name': 'Vin-Cham', 'updated_at': ''},
              'candidates': [],
            });
          case 'api/apps':
            return _json({'ok': true, 'apps': []});
          case 'api/catalog':
            return _json({'ok': true, 'services': []});
          case 'api/voice/resolve':
            return _json({
              'ok': true,
              'action': 'mic_assign',
              'message': '已把麦克风交给 True Spectral',
            });
        }
        return _json({'ok': false}, 404);
      }),
    );
    await pumpShell(
      tester,
      hub: hub,
      speech: ScriptedSpeech(['把麦给 True Spectral']),
      library: library,
    );
    await openTab(tester, 'Gate');
    await tester.tap(find.byKey(const ValueKey('port-voice-switch')));
    await tester.pumpAndSettle();
    expect(library.stored, [
      (VoiceprintSampleSource.voiceCommand, '把麦给 True Spectral'),
    ]);
    expect(find.textContaining('已写入声纹库'), findsOneWidget);
  });

  testWidgets('Gate voice switch: failed command does not store a sample', (
    tester,
  ) async {
    final library = RecordingLibrary();
    final hub = GateHubClient(
      baseUri: Uri.parse('https://omb.x-connect.ai/port-app/hub/'),
      client: MockClient((req) async {
        final path = req.url.path.replaceFirst('/port-app/hub/', '');
        switch (path) {
          case 'api/mic':
            return _json({
              'ok': true,
              'holder': {'id': 'vincham', 'name': 'Vin-Cham', 'updated_at': ''},
              'candidates': [],
            });
          case 'api/apps':
            return _json({'ok': true, 'apps': []});
          case 'api/catalog':
            return _json({'ok': true, 'services': []});
          case 'api/voice/resolve':
            return _json({'ok': false, 'action': 'not_found', 'message': '没找到'});
        }
        return _json({'ok': false}, 404);
      }),
    );
    await pumpShell(
      tester,
      hub: hub,
      speech: ScriptedSpeech(['把麦给不存在']),
      library: library,
    );
    await openTab(tester, 'Gate');
    await tester.tap(find.byKey(const ValueKey('port-voice-switch')));
    await tester.pumpAndSettle();
    expect(library.stored, isEmpty);
    expect(find.textContaining('没找到'), findsOneWidget);
  });

  testWidgets('Setting voice semantic: success stores a voiceprint sample', (
    tester,
  ) async {
    final saved = <String>[];
    final library = RecordingLibrary();
    await pumpShell(
      tester,
      speech: ScriptedSpeech(['芝麻开门']),
      semanticSaver: (p) async => saved.add(p),
      library: library,
    );
    await openTab(tester, 'Setting');
    await tester.tap(find.byKey(const ValueKey('semantic-password-voice')));
    await tester.pumpAndSettle();

    expect(saved, ['芝麻开门']);
    expect(library.stored, [
      (VoiceprintSampleSource.semanticPassword, '芝麻开门'),
    ]);
    expect(find.textContaining('已写入声纹库'), findsOneWidget);
  });

  testWidgets('Setting voice semantic: failed save does not store a sample', (
    tester,
  ) async {
    final library = RecordingLibrary();
    await pumpShell(
      tester,
      speech: ScriptedSpeech(['芝麻开门']),
      semanticSaver: (_) async => throw StateError('核心拒绝'),
      library: library,
    );
    await openTab(tester, 'Setting');
    await tester.tap(find.byKey(const ValueKey('semantic-password-voice')));
    await tester.pumpAndSettle();

    expect(library.stored, isEmpty);
    expect(find.textContaining('语义密码保存失败'), findsOneWidget);
  });

  testWidgets('Setting listening test: pass stores sample, mismatch does not', (
    tester,
  ) async {
    final library = RecordingLibrary();
    await pumpShell(
      tester,
      speech: ScriptedSpeech(['芝麻开门', '芝麻开门', '不对']),
      library: library,
    );
    await openTab(tester, 'Setting');
    await tester.tap(find.byKey(const ValueKey('mic-semantic-voice')));
    await tester.pumpAndSettle();
    expect(library.stored, [
      (VoiceprintSampleSource.micSemantic, '芝麻开门'),
    ]);

    await tester.tap(find.byKey(const ValueKey('listening-test-button')));
    await tester.pumpAndSettle();
    expect(library.stored.length, 2);
    expect(library.stored.last.$1, VoiceprintSampleSource.listeningTest);

    await tester.tap(find.byKey(const ValueKey('listening-test-button')));
    await tester.pumpAndSettle();
    expect(library.stored.length, 2);
    expect(find.textContaining('听音测试未通过'), findsOneWidget);
  });

  testWidgets('Setting listening test without an enrolled phrase reports why', (
    tester,
  ) async {
    final library = RecordingLibrary();
    await pumpShell(
      tester,
      speech: ScriptedSpeech(['芝麻开门']),
      library: library,
    );
    await openTab(tester, 'Setting');
    await tester.tap(find.byKey(const ValueKey('listening-test-button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('尚未录入语义密码'), findsOneWidget);
    expect(library.stored, isEmpty);
  });

  testWidgets('Setting shows the concrete reason when device list is unavailable', (
    tester,
  ) async {
    await pumpShell(
      tester,
      channel: FakeOverlayChannel(
        result: OverlayChannelResult.unavailable('通道未接入'),
      ),
    );
    await openTab(tester, 'Setting');
    expect(find.byKey(const ValueKey('setting-devices-error')), findsOneWidget);
    expect(find.textContaining('通道未接入'), findsOneWidget);
  });

  test('dedupe: same utterance is stored once; different source is stored', () async {
    final inner = RecordingLibrary();
    final dedupe = DedupingVoiceprintSampleLibrary(inner);
    final wav = Uint8List.fromList([1, 2, 3]);
    final first = await dedupe.store(
      wavBytes: wav,
      transcript: '芝麻开门',
      source: VoiceprintSampleSource.semanticPassword,
    );
    final second = await dedupe.store(
      wavBytes: wav,
      transcript: '芝麻开门',
      source: VoiceprintSampleSource.semanticPassword,
    );
    final third = await dedupe.store(
      wavBytes: wav,
      transcript: '芝麻开门',
      source: VoiceprintSampleSource.listeningTest,
    );
    expect(first.stored, isTrue);
    expect(second.duplicate, isTrue);
    expect(third.stored, isTrue);
    expect(inner.stored.length, 2);
  });

  test('Port backend writer reports missing endpoint instead of faking storage', () async {
    final store = PortSessionStore(storage: MemoryPortSessionStorage());
    await store.remember('token-1');
    final lib = PortBackendVoiceprintSampleLibrary(
      session: store,
      httpClient: MockClient((req) async => http.Response('not found', 404)),
    );
    final result = await lib.store(
      wavBytes: Uint8List.fromList([1, 2, 3]),
      transcript: '芝麻开门',
      source: VoiceprintSampleSource.semanticPassword,
    );
    expect(result.stored, isFalse);
    expect(result.message, contains('声纹库写入接口尚未提供'));
    expect(result.message, contains('404'));
  });
}
