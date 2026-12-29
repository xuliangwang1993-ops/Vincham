import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/gate_lock/voice_lock_speech.dart';
import 'package:soundtitle/overlay/overlay_channel.dart';
import 'package:soundtitle/overlay/overlay_channel_client.dart';
import 'package:soundtitle/overlay/overlay_panel.dart';
import 'package:soundtitle/overlay/overlay_profile_store.dart';
import 'package:soundtitle/overlay/overlay_voice.dart';

/// Fake `vincham/overlay` channel recording calls and returning scriptable maps.
class FakeOverlayChannel implements OverlayChannel {
  FakeOverlayChannel({
    this.onConnect = const OverlayChannelResult(
      state: OverlayConnectionState.connected,
      ok: true,
    ),
    this.onStatus = const OverlayChannelResult(
      state: OverlayConnectionState.disconnected,
      ok: true,
    ),
    this.onDisconnect = const OverlayChannelResult(
      state: OverlayConnectionState.disconnected,
      ok: true,
    ),
    this.onProvision = const OverlayChannelResult(
      state: OverlayConnectionState.disconnected,
      ok: true,
      configured: true,
    ),
  });

  OverlayChannelResult Function(String profileId)? onOverlayProfilesCall;
  OverlayChannelResult onConnect;
  OverlayChannelResult onStatus;
  OverlayChannelResult onDisconnect;
  OverlayChannelResult onProvision;

  /// Results returned by successive `revokeCurrentProfile` calls.
  final List<OverlayChannelResult> revokeResults = [];
  final List<String> revokeArgs = [];
  final List<String> calls = <String>[];

  @override
  Future<OverlayChannelResult> connect(String profileId) async {
    calls.add('connect:$profileId');
    return onConnect;
  }

  @override
  Future<OverlayChannelResult> disconnect() async {
    calls.add('disconnect');
    return onDisconnect;
  }

  @override
  Future<OverlayChannelResult> status() async {
    calls.add('status');
    return onStatus;
  }

  @override
  Future<OverlayChannelResult> provision(String profileId) async {
    calls.add('provision:$profileId');
    return onProvision;
  }

  @override
  Future<OverlayChannelResult> overlayProfiles(String profileId) async {
    calls.add('overlayProfiles:$profileId');
    final fn = onOverlayProfilesCall;
    if (fn != null) return fn(profileId);
    return OverlayChannelResult(
      state: onStatus.state,
      ok: true,
      configured: onStatus.state == OverlayConnectionState.disconnected,
      devices: const [],
    );
  }

  @override
  Future<OverlayChannelResult> revokeCurrentProfile(
    String profileId,
    String deviceId,
  ) async {
    calls.add('revokeCurrentProfile:$profileId:$deviceId');
    revokeArgs.add('$profileId|$deviceId');
    if (revokeResults.isNotEmpty) return revokeResults.removeAt(0);
    return const OverlayChannelResult(
      state: OverlayConnectionState.disconnected,
      ok: true,
      configured: true,
    );
  }
}

class ScriptedSpeech implements VoiceLockSpeech {
  ScriptedSpeech({
    this.transcript,
    this.sttAvailable = true,
    this.message = '',
  });

  String? transcript;
  bool sttAvailable;
  String message;
  int calls = 0;

  @override
  String get description => 'scripted';

  @override
  Future<SpokenAttempt> capture({String lang = 'zh-CN'}) async {
    calls++;
    return SpokenAttempt(
      transcript: transcript,
      sttAvailable: sttAvailable,
      message: message,
    );
  }
}

class _ThrowingSpeech implements VoiceLockSpeech {
  @override
  String get description => 'throwing';

  @override
  Future<SpokenAttempt> capture({String lang = 'zh-CN'}) async {
    throw StateError('mic denied');
  }
}

OverlayProfileConfig _profile([String id = 'gate-1']) =>
    OverlayProfileConfig(profileId: id, displayName: 'Gate 1');

Map<String, dynamic> _devMap({
  String id = 'dev-self',
  String name = '',
  String? ip,
  int? sshPort,
  bool? online = true,
  bool allowsSsh = false,
  bool self = true,
  List<String> aclIds = const [],
}) => {
  'deviceId': id,
  if (name.isNotEmpty) 'displayName': name,
  'virtualIp': ?ip,
  'sshPort': ?sshPort,
  'online': ?online,
  'allowsSsh': allowsSsh,
  'isCurrentDevice': self,
  'aclIds': aclIds,
};

void main() {
  group('OverlayConnectionState / channel result', () {
    test('parses five allowed states and collapses unknown to error', () {
      expect(
        OverlayConnectionState.parse('disconnected'),
        OverlayConnectionState.disconnected,
      );
      expect(
        OverlayConnectionState.parse('connecting'),
        OverlayConnectionState.connecting,
      );
      expect(
        OverlayConnectionState.parse('connected'),
        OverlayConnectionState.connected,
      );
      expect(
        OverlayConnectionState.parse('disconnecting'),
        OverlayConnectionState.disconnecting,
      );
      expect(
        OverlayConnectionState.parse('error'),
        OverlayConnectionState.error,
      );
      expect(
        OverlayConnectionState.parse('tunnel_up'),
        OverlayConnectionState.error,
      );
      expect(OverlayConnectionState.parse(null), OverlayConnectionState.error);
    });

    test('unavailable channel is never connected and not configured', () {
      final r = OverlayChannelResult.unavailable();
      expect(r.channelAvailable, isFalse);
      expect(r.state, OverlayConnectionState.error);
      expect(r.ok, isFalse);
      expect(r.configured, isFalse);
      expect(r.isConnected, isFalse);
      expect(r.code, 'channel_unavailable');
    });

    test('OverlayDeviceSummary unknown IP/port shows 未上报', () {
      final unknown = OverlayDeviceSummary.fromMap({
        'deviceId': 'd1',
        'allowsSsh': true,
      });
      expect(unknown.ipText, '未上报');
      expect(unknown.sshText, '未上报');

      final knownIpOnly = OverlayDeviceSummary.fromMap({
        'deviceId': 'd1',
        'virtualIp': '100.64.0.3',
        'allowsSsh': true,
      });
      expect(knownIpOnly.ipText, '100.64.0.3');
      expect(knownIpOnly.sshText, '未上报');

      final full = OverlayDeviceSummary.fromMap(
        _devMap(ip: '100.64.0.3', sshPort: 22, allowsSsh: true),
      );
      expect(full.ipText, '100.64.0.3');
      expect(full.sshText, '100.64.0.3:22');

      final noSshAcl = OverlayDeviceSummary.fromMap({
        'deviceId': 'd1',
        'virtualIp': '100.64.0.3',
        'allowsSsh': false,
        'sshPort': 22,
      });
      expect(noSshAcl.sshText, '未授权');
    });

    test(
      'OverlayChannelResult.fromMap parses devices, snake_case and configured',
      () {
        final r = OverlayChannelResult.fromMap({
          'state': 'connected',
          'ok': true,
          'configured': true,
          'devices': [
            {
              'device_id': 'd2',
              'display_name': 'server',
              'virtual_ip': '10.88.0.3',
              'online': true,
              'services': [
                {'name': 'ssh', 'protocol': 'ssh', 'port': 2222},
              ],
            },
          ],
        });
        expect(r.configured, isTrue);
        expect(r.devices, hasLength(1));
        expect(r.devices!.single.deviceId, 'd2');
        expect(r.devices!.single.label, 'server');
        expect(r.devices!.single.allowsSsh, isTrue);
        expect(r.devices!.single.sshPort, 2222);
        expect(r.devices!.single.sshText, '10.88.0.3:2222');

        final omitted = OverlayChannelResult.fromMap({
          'state': 'disconnected',
          'ok': false,
        });
        expect(omitted.devices, isNull);
        final empty = OverlayChannelResult.fromMap({
          'state': 'disconnected',
          'configured': true,
          'devices': [],
        });
        expect(empty.devices, isEmpty);
      },
    );
  });

  group('MethodChannelOverlay fixed contract', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel(MethodChannelOverlay.channelName);
    late List<MethodCall> calls;
    late Map<String, dynamic> Function(MethodCall call) responder;

    setUp(() {
      calls = [];
      responder = (call) {
        switch (call.method) {
          case 'status':
            return {'state': 'disconnected', 'ok': true};
          case 'connect':
            return {'state': 'connecting', 'ok': true};
          case 'disconnect':
            return {'state': 'disconnecting', 'ok': true};
          case 'provision':
            return {'state': 'disconnected', 'ok': true, 'configured': true};
          case 'overlayProfiles':
            return {
              'state': 'disconnected',
              'ok': true,
              'configured': true,
              'devices': [_devMap()],
            };
          case 'revokeCurrentProfile':
            return {
              'state': 'disconnected',
              'ok': true,
              'configured': true,
              'devices': [],
            };
        }
        return {'state': 'error', 'ok': false};
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return responder(call);
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('connect & provision pass only profileId', () async {
      final client = MethodChannelOverlay();
      await client.connect('gate-1');
      expect(Map<String, dynamic>.from(calls.last.arguments as Map).keys, [
        'profileId',
      ]);
      final p = await client.provision('gate-1');
      expect(Map<String, dynamic>.from(calls.last.arguments as Map).keys, [
        'profileId',
      ]);
      expect(p.configured, isTrue);
    });

    test('disconnect & status take no arguments', () async {
      final client = MethodChannelOverlay();
      await client.disconnect();
      await client.status();
      expect(calls.every((c) => c.arguments == null), isTrue);
    });

    test(
      'overlayProfiles({profileId}) returns configured, state and devices',
      () async {
        final r = await MethodChannelOverlay().overlayProfiles('gate-1');
        expect(calls.single.method, 'overlayProfiles');
        final args = Map<String, dynamic>.from(calls.single.arguments as Map);
        expect(args.keys, ['profileId']);
        expect(args['profileId'], 'gate-1');
        expect(r.configured, isTrue);
        expect(r.state, OverlayConnectionState.disconnected);
        expect(r.devices, hasLength(1));
      },
    );

    test('revokeCurrentProfile({profileId, deviceId}) sends exactly those two keys', () async {
      final r = await MethodChannelOverlay().revokeCurrentProfile(
        'gate-1',
        'dev-self',
      );
      expect(calls.single.method, 'revokeCurrentProfile');
      final args = Map<String, dynamic>.from(calls.single.arguments as Map);
      expect(args.keys.toSet(), {'profileId', 'deviceId'});
      expect(args['profileId'], 'gate-1');
      expect(args['deviceId'], 'dev-self');
      expect(r.ok, isTrue);
    });

    test(
      'invalid profileId / deviceId rejected locally without channel calls',
      () async {
        final client = MethodChannelOverlay();
        final badP = await client.revokeCurrentProfile('bad id', 'dev-self');
        expect(badP.code, 'invalid_profile_id');
        final badD = await client.revokeCurrentProfile('gate-1', '');
        expect(badD.code, 'invalid_device_id');
        final badO = await client.overlayProfiles('../x');
        expect(badO.code, 'invalid_profile_id');
        expect(calls, isEmpty);
      },
    );

    test(
      'missing plugin returns channel_unavailable with configured=false',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        final client = MethodChannelOverlay();
        for (final r in [
          await client.status(),
          await client.connect('gate-1'),
          await client.provision('gate-1'),
          await client.overlayProfiles('gate-1'),
          await client.revokeCurrentProfile('gate-1', 'dev-self'),
          await client.disconnect(),
        ]) {
          expect(r.channelAvailable, isFalse);
          expect(r.code, 'channel_unavailable');
          expect(r.configured, isFalse);
          expect(r.isConnected, isFalse);
        }
      },
    );
  });

  group('Profile store & boundary', () {
    test('profile store rejects key, token, session and bootstrap fields', () {
      for (final forbidden in [
        {'profileId': 'gate-1', 'privateKey': 'x'},
        {'profileId': 'gate-1', 'private_key': 'x'},
        {'profileId': 'gate-1', 'enrollmentToken': 'x'},
        {'profileId': 'gate-1', 'sessionCredential': 'x'},
        {'profileId': 'gate-1', 'identity': 'x'},
        {'profileId': 'gate-1', 'bootstrap': 'x'},
      ]) {
        expect(decodeOverlayProfile(forbidden), isNull, reason: '$forbidden');
      }
      expect(
        decodeOverlayProfile({'profileId': 'gate-1'})?.profileId,
        'gate-1',
      );
    });
  });

  group('Overlay voice intents parser', () {
    test('recognizes connect, disconnect, ssh and revoke', () {
      expect(
        parseOverlayVoiceIntent('连接设备网络').action,
        OverlayVoiceAction.connect,
      );
      expect(
        parseOverlayVoiceIntent('断开设备网络').action,
        OverlayVoiceAction.disconnect,
      );
      final ssh = parseOverlayVoiceIntent('SSH 到 dev-self');
      expect(ssh.action, OverlayVoiceAction.ssh);
      expect(ssh.deviceQuery, 'dev-self');
      final rev = parseOverlayVoiceIntent('撤销对 当前设备 的授权');
      expect(rev.action, OverlayVoiceAction.revokeAuthorization);
      expect(rev.deviceQuery, '当前设备');
    });

    test('rejects shell-like or arbitrary commands', () {
      expect(
        parseOverlayVoiceIntent('ssh server && rm -rf /').action,
        OverlayVoiceAction.unsupported,
      );
      expect(
        parseOverlayVoiceIntent('帮我订一杯咖啡').action,
        OverlayVoiceAction.unsupported,
      );
    });
  });

  group('OverlayPanel widget (fixed contract)', () {
    Future<void> pump(
      WidgetTester tester, {
      required OverlayChannel channel,
      required OverlayProfileStore store,
      VoiceLockSpeech? speech,
      bool Function(String url)? openUrl,
      Future<bool> Function(String url)? onOpenUrl,
    }) async {
      tester.view.physicalSize = const Size(520, 2800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: OverlayPanel(
                channel: channel,
                profileStore: store,
                speech: speech,
                openUrl: openUrl,
                onOpenUrl: onOpenUrl,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('no UI input field for token/key/secret is present', (
      tester,
    ) async {
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        store: MemoryOverlayProfileStore(_profile()),
      );
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('enrollmentToken'), findsNothing);
      expect(find.textContaining('token'), findsNothing);
    });

    testWidgets(
      'renders devices from overlayProfiles with known and unknown IP/port',
      (tester) async {
        final channel =
            FakeOverlayChannel(
                onStatus: const OverlayChannelResult(
                  state: OverlayConnectionState.connected,
                  ok: true,
                ),
              )
              ..onOverlayProfilesCall = (_) => OverlayChannelResult(
                state: OverlayConnectionState.connected,
                ok: true,
                configured: true,
                devices: [
                  OverlayDeviceSummary.fromMap(
                    _devMap(
                      id: 'dev-self',
                      name: '本机',
                      ip: '10.88.0.2',
                      sshPort: 22,
                      allowsSsh: true,
                      aclIds: ['acl-1'],
                    ),
                  ),
                  OverlayDeviceSummary.fromMap(
                    _devMap(
                      id: 'srv-1',
                      name: 'linux-server',
                      self: false,
                      allowsSsh: true,
                    ),
                  ),
                ],
              );
        await pump(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(_profile()),
        );
        expect(channel.calls, contains('overlayProfiles:gate-1'));
        expect(find.text('连接状态：已连接'), findsOneWidget);
        expect(find.text('配置状态：已配置（原生受信配置）'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('overlay-device-dev-self')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('overlay-device-srv-1')),
          findsOneWidget,
        );
        expect(
          find.textContaining('IP 10.88.0.2 · SSH 10.88.0.2:22'),
          findsOneWidget,
        );
        expect(find.textContaining('IP 未上报 · SSH 未上报'), findsOneWidget);
        // Only the profile's own device offers 撤销.
        expect(
          find.byKey(const ValueKey('overlay-revoke-dev-self')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('overlay-revoke-srv-1')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'missing profile shows 未配置, disables actions, calls no channel',
      (tester) async {
        final channel = FakeOverlayChannel(
          onStatus: const OverlayChannelResult(
            state: OverlayConnectionState.connected,
            ok: true,
          ),
        );
        await pump(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(),
        );
        expect(find.text('连接状态：未配置（未连接）'), findsOneWidget);
        expect(find.textContaining('已连接'), findsNothing);
        expect(channel.calls, isEmpty);
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const ValueKey('overlay-connect')),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.byKey(const ValueKey('overlay-provision')),
              )
              .onPressed,
          isNull,
        );
      },
    );

    testWidgets(
      'channel unavailable never shows connected even if status lies',
      (tester) async {
        final channel = FakeOverlayChannel(
          onStatus: const OverlayChannelResult(
            state: OverlayConnectionState.connected,
            ok: true,
            channelAvailable: false,
          ),
        )..onOverlayProfilesCall = (_) => OverlayChannelResult.unavailable();
        await pump(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(_profile()),
        );
        expect(find.text('连接状态：通道不可用（未连接）'), findsOneWidget);
        expect(find.textContaining('已连接'), findsNothing);
      },
    );

    testWidgets(
      'overlayProfiles reports configured=false -> connect disabled',
      (tester) async {
        final channel =
            FakeOverlayChannel(
                onProvision: const OverlayChannelResult(
                  state: OverlayConnectionState.disconnected,
                  ok: true,
                  configured: true,
                ),
              )
              ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
                state: OverlayConnectionState.disconnected,
                ok: true,
                configured: false,
                devices: [],
              );
        await pump(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(_profile()),
        );
        expect(find.text('配置状态：未配置'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const ValueKey('overlay-connect')),
              )
              .onPressed,
          isNull,
        );
      },
    );

    testWidgets('provision success then overlayProfiles refreshes devices', (
      tester,
    ) async {
      var provisioned = false;
      final channel = FakeOverlayChannel()
        ..onProvision = const OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
        );
      channel.onOverlayProfilesCall = (_) => provisioned
          ? OverlayChannelResult(
              state: OverlayConnectionState.disconnected,
              ok: true,
              configured: true,
              devices: [OverlayDeviceSummary.fromMap(_devMap(ip: '10.88.0.2'))],
            )
          : OverlayChannelResult(
              state: OverlayConnectionState.error,
              ok: false,
              code: 'bootstrap_missing',
              message: 'no bootstrap',
              configured: false,
            );
      channel.onProvision = const OverlayChannelResult(
        state: OverlayConnectionState.disconnected,
        ok: true,
        configured: true,
      );
      // First reload gets bootstrap_missing; then provision succeeds.
      await pump(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
      );
      expect(find.text('暂无可显示的设备'), findsOneWidget);
      provisioned = true;
      await tester.tap(find.byKey(const ValueKey('overlay-provision')));
      await tester.pumpAndSettle();
      expect(channel.calls, contains('provision:gate-1'));
      expect(find.textContaining('原生配置已就绪'), findsOneWidget);
      expect(find.textContaining('IP 10.88.0.2'), findsOneWidget);
      // avoid analyzer unused warning on closure
    });

    testWidgets('provision failure shows 未配置 and disables connect', (
      tester,
    ) async {
      final channel =
          FakeOverlayChannel(
              onProvision: const OverlayChannelResult(
                state: OverlayConnectionState.error,
                ok: false,
                code: 'bootstrap_missing',
                message: 'no pre-provisioned overlay bootstrap',
                configured: false,
              ),
            )
            ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
              state: OverlayConnectionState.error,
              ok: false,
              code: 'bootstrap_missing',
              configured: false,
            );
      await pump(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-provision')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('未配置：no pre-provisioned overlay bootstrap'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('overlay-connect')))
            .onPressed,
        isNull,
      );
    });

    testWidgets(
      'revoke confirms then calls revokeCurrentProfile with profileId + deviceId and refreshes',
      (tester) async {
        var revoked = false;
        final channel = FakeOverlayChannel();
        channel.onOverlayProfilesCall = (_) => OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
          devices: revoked
              ? const []
              : [
                  OverlayDeviceSummary.fromMap(
                    _devMap(id: 'dev-self', name: '手机'),
                  ),
                ],
        );
        channel.revokeResults.add(
          const OverlayChannelResult(
            state: OverlayConnectionState.disconnected,
            ok: true,
            configured: true,
            devices: [],
          ),
        );
        await pump(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(_profile()),
        );
        expect(
          find.byKey(const ValueKey('overlay-revoke-dev-self')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('overlay-revoke-dev-self')));
        await tester.pumpAndSettle();
        expect(channel.revokeArgs, isEmpty);
        expect(find.textContaining('仅限该 profile 自身的设备'), findsOneWidget);

        revoked = true;
        await tester.tap(find.byKey(const ValueKey('overlay-confirm-yes')));
        await tester.pumpAndSettle();
        expect(channel.revokeArgs, ['gate-1|dev-self']);
        expect(find.text('已撤销 手机 的当前授权'), findsOneWidget);
        expect(find.text('暂无可显示的设备'), findsOneWidget);
        // Refreshed after revoke.
        expect(
          channel.calls.where((c) => c == 'overlayProfiles:gate-1').length,
          greaterThanOrEqualTo(2),
        );
      },
    );

    testWidgets(
      'revoke failure keeps real previous device list and connection state',
      (tester) async {
        final channel = FakeOverlayChannel(
          onStatus: const OverlayChannelResult(
            state: OverlayConnectionState.connected,
            ok: true,
          ),
        );
        channel.onOverlayProfilesCall = (_) => OverlayChannelResult(
          state: OverlayConnectionState.connected,
          ok: true,
          configured: true,
          devices: [
            OverlayDeviceSummary.fromMap(_devMap(id: 'dev-self', name: '手机')),
          ],
        );
        channel.revokeResults.add(
          const OverlayChannelResult(
            state: OverlayConnectionState.error,
            ok: false,
            code: 'device_mismatch',
            message: 'only this profile\'s own device can be revoked',
          ),
        );
        await pump(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(_profile()),
        );
        expect(find.text('连接状态：已连接'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('overlay-revoke-dev-self')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('overlay-confirm-yes')));
        await tester.pumpAndSettle();

        expect(find.textContaining('撤销失败'), findsOneWidget);
        expect(find.textContaining('only this profile'), findsWidgets);
        // Real connection state and device are still present (refreshed from channel).
        expect(find.text('连接状态：已连接'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('overlay-device-dev-self')),
          findsOneWidget,
        );
        expect(find.textContaining('IP 未上报'), findsOneWidget);
      },
    );

    testWidgets('revoke cancellation sends no channel revoke', (tester) async {
      final channel = FakeOverlayChannel()
        ..onOverlayProfilesCall = (_) => OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
          devices: [OverlayDeviceSummary.fromMap(_devMap(id: 'dev-self'))],
        );
      await pump(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-revoke-dev-self')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(channel.revokeArgs, isEmpty);
    });

    testWidgets('voice connect wires speech -> intent -> confirm -> connect', (
      tester,
    ) async {
      final channel =
          FakeOverlayChannel(
              onProvision: const OverlayChannelResult(
                state: OverlayConnectionState.disconnected,
                ok: true,
                configured: true,
              ),
            )
            ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
              state: OverlayConnectionState.disconnected,
              ok: true,
              configured: true,
              devices: [],
            );
      await pump(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: '连接设备网络'),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-provision')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('识别到：「连接设备网络」'), findsOneWidget);
      expect(channel.calls.where((c) => c.startsWith('connect')), isEmpty);
      await tester.tap(find.byKey(const ValueKey('overlay-confirm-yes')));
      await tester.pumpAndSettle();
      expect(channel.calls, contains('connect:gate-1'));
    });

    testWidgets('voice revoke only targets the profile own device', (
      tester,
    ) async {
      final channel = FakeOverlayChannel()
        ..onOverlayProfilesCall = (_) => OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
          devices: [
            OverlayDeviceSummary.fromMap(_devMap(id: 'dev-self', self: true)),
            OverlayDeviceSummary.fromMap(
              _devMap(id: 'srv-peer', name: 'srv-peer', self: false),
            ),
          ],
        );
      await pump(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: '撤销对 srv-peer 的授权'),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('不是当前设备'), findsOneWidget);
      expect(channel.revokeArgs, isEmpty);
      expect(find.byKey(const ValueKey('overlay-confirm-yes')), findsNothing);
    });

    testWidgets(
      'speech unavailable falls back to text input and still confirms',
      (tester) async {
        final channel = FakeOverlayChannel()
          ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
            state: OverlayConnectionState.disconnected,
            ok: true,
            configured: false,
            devices: [],
          );
        await pump(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(_profile()),
          speech: ScriptedSpeech(sttAvailable: false, message: '此版本未接入语音识别'),
        );
        await tester.tap(find.byKey(const ValueKey('overlay-voice')));
        await tester.pumpAndSettle();
        expect(find.text('此版本未接入语音识别'), findsWidgets);
        await tester.enterText(
          find.byKey(const ValueKey('overlay-voice-command-field')),
          '断开设备网络',
        );
        await tester.tap(
          find.byKey(const ValueKey('overlay-voice-command-submit')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('识别到：「断开设备网络」'), findsOneWidget);
        expect(channel.calls, isNot(contains('disconnect')));
        await tester.tap(find.byKey(const ValueKey('overlay-confirm-yes')));
        await tester.pumpAndSettle();
        expect(channel.calls, contains('disconnect'));
      },
    );

    testWidgets('empty transcript reports and offers fallback', (tester) async {
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: ''),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('没有识别到语音'), findsWidgets);
      expect(
        find.byKey(const ValueKey('overlay-voice-command-field')),
        findsOneWidget,
      );
    });

    testWidgets('throwing speech reports failure and does not crash', (
      tester,
    ) async {
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        store: MemoryOverlayProfileStore(_profile()),
        speech: _ThrowingSpeech(),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('语音识别失败'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('unsupported shell-like speech is refused and never executed', (
      tester,
    ) async {
      final channel = FakeOverlayChannel();
      await pump(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: 'ssh server; rm -rf /'),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('不接受任意命令'), findsOneWidget);
      expect(find.byKey(const ValueKey('overlay-confirm-yes')), findsNothing);
      expect(channel.calls.where((c) => c.startsWith('connect')), isEmpty);
    });

    testWidgets('voice SSH with unreported IP/port does not open URL', (
      tester,
    ) async {
      final opened = <String>[];
      final channel = FakeOverlayChannel()
        ..onOverlayProfilesCall = (_) => OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
          devices: [
            OverlayDeviceSummary.fromMap(
              _devMap(allowsSsh: true, ip: null, sshPort: null),
            ),
          ],
        );
      await pump(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: 'SSH 到 dev-self'),
        openUrl: (u) {
          opened.add(u);
          return true;
        },
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('IP / 端口未上报'), findsOneWidget);
      expect(opened, isEmpty);
    });
  });

  group('C regression: necessary user-visible paths', () {
    Future<void> pumpPanel(
      WidgetTester tester, {
      required OverlayChannel channel,
      required OverlayProfileStore store,
      VoiceLockSpeech? speech,
    }) async {
      tester.view.physicalSize = const Size(520, 2800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: OverlayPanel(
                channel: channel,
                profileStore: store,
                speech: speech,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('provision response without configured is shown as 未配置', (
      tester,
    ) async {
      final channel =
          FakeOverlayChannel(
              onProvision: const OverlayChannelResult(
                state: OverlayConnectionState.disconnected,
                ok: true,
              ),
            )
            ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
              state: OverlayConnectionState.disconnected,
              ok: true,
              configured: false,
              devices: [],
            );
      await pumpPanel(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-provision')));
      await tester.pumpAndSettle();
      expect(find.textContaining('未配置'), findsWidgets);
      expect(find.text('配置状态：未配置'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('overlay-connect')))
            .onPressed,
        isNull,
      );
    });

    testWidgets('connect failure marks profile as 未配置 and disables connect', (
      tester,
    ) async {
      var connectFailed = false;
      final channel =
          FakeOverlayChannel(
              onProvision: const OverlayChannelResult(
                state: OverlayConnectionState.disconnected,
                ok: true,
                configured: true,
              ),
              onConnect: const OverlayChannelResult(
                state: OverlayConnectionState.error,
                ok: false,
                code: 'profile_not_found',
                message: 'no protected overlay profile for this profileId',
              ),
            )
            ..onOverlayProfilesCall = (_) => OverlayChannelResult(
              state: OverlayConnectionState.disconnected,
              ok: true,
              configured: !connectFailed,
              devices: const [],
            );
      await pumpPanel(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('overlay-connect')))
            .onPressed,
        isNotNull,
      );
      connectFailed = true;
      await tester.tap(find.byKey(const ValueKey('overlay-connect')));
      await tester.pumpAndSettle();
      expect(find.textContaining('no protected overlay profile'), findsWidgets);
      expect(find.text('配置状态：未配置'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('overlay-connect')))
            .onPressed,
        isNull,
      );
    });

    testWidgets(
      'voice connect is refused before confirmation when unconfigured',
      (tester) async {
        final channel =
            FakeOverlayChannel(
                onProvision: const OverlayChannelResult(
                  state: OverlayConnectionState.error,
                  ok: false,
                  code: 'bootstrap_missing',
                  message: 'missing bootstrap',
                  configured: false,
                ),
              )
              ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
                state: OverlayConnectionState.disconnected,
                ok: true,
                configured: false,
                devices: [],
              );
        await pumpPanel(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(_profile()),
          speech: ScriptedSpeech(transcript: '连接设备网络'),
        );
        await tester.tap(find.byKey(const ValueKey('overlay-provision')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('overlay-voice')));
        await tester.pumpAndSettle();
        expect(find.text('设备网络未配置，请先点「配置 Gate」'), findsOneWidget);
        expect(find.byKey(const ValueKey('overlay-confirm-yes')), findsNothing);
        expect(channel.calls.where((c) => c.startsWith('connect')), isEmpty);
      },
    );

    testWidgets('voice connect cancelled does not call connect', (
      tester,
    ) async {
      final channel =
          FakeOverlayChannel(
              onProvision: const OverlayChannelResult(
                state: OverlayConnectionState.disconnected,
                ok: true,
                configured: true,
              ),
            )
            ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
              state: OverlayConnectionState.disconnected,
              ok: true,
              configured: true,
              devices: [],
            );
      await pumpPanel(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: '连接设备网络'),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-provision')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(channel.calls.where((c) => c.startsWith('connect')), isEmpty);
    });

    testWidgets('allowsSsh false renders 未授权 and unknown renders 未上报 in list', (
      tester,
    ) async {
      final channel = FakeOverlayChannel()
        ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
          devices: [
            OverlayDeviceSummary(
              deviceId: 'no-ssh',
              virtualIp: '10.88.0.3',
              allowsSsh: false,
              isCurrentDevice: false,
            ),
            OverlayDeviceSummary(
              deviceId: 'unknown-ssh',
              virtualIp: '10.88.0.4',
              allowsSsh: null,
              isCurrentDevice: false,
            ),
          ],
        );
      await pumpPanel(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
      );
      expect(find.textContaining('IP 10.88.0.3 · SSH 未授权'), findsOneWidget);
      expect(find.textContaining('IP 10.88.0.4 · SSH 未上报'), findsOneWidget);
    });

    testWidgets('voice SSH for allowsSsh false shows 未获得 SSH 授权', (
      tester,
    ) async {
      final channel = FakeOverlayChannel()
        ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
          devices: [
            OverlayDeviceSummary(
              deviceId: 'no-ssh',
              virtualIp: '10.88.0.3',
              allowsSsh: false,
            ),
          ],
        );
      await pumpPanel(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: 'SSH 到 no-ssh'),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('未获得 SSH 授权'), findsOneWidget);
    });

    testWidgets('voice SSH for unknown allowsSsh shows 未上报', (tester) async {
      final channel = FakeOverlayChannel()
        ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
          devices: [
            OverlayDeviceSummary(
              deviceId: 'unknown-ssh',
              virtualIp: '10.88.0.4',
              allowsSsh: null,
            ),
          ],
        );
      await pumpPanel(
        tester,
        channel: channel,
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: 'SSH 到 unknown-ssh'),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('SSH 授权状态未上报'), findsOneWidget);
    });

    testWidgets(
      'native failure returning devices: [] keeps prior real list and marks stale',
      (tester) async {
        var failNext = false;
        final channel = FakeOverlayChannel();
        channel.onOverlayProfilesCall = (_) {
          if (failNext) {
            // B's failure path returns configured/state with devices: [].
            return const OverlayChannelResult(
              state: OverlayConnectionState.error,
              ok: false,
              code: 'session_expired',
              message: 'session expired',
              configured: true,
              devices: [],
            );
          }
          return OverlayChannelResult(
            state: OverlayConnectionState.connected,
            ok: true,
            configured: true,
            devices: [
              const OverlayDeviceSummary(
                deviceId: 'srv-1',
                virtualIp: '10.88.0.3',
                allowsSsh: true,
                sshPort: 22,
              ),
            ],
          );
        };
        await pumpPanel(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(_profile()),
        );
        expect(
          find.byKey(const ValueKey('overlay-device-srv-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('overlay-devices-stale')),
          findsNothing,
        );

        failNext = true;
        await tester.tap(find.byKey(const ValueKey('overlay-refresh')));
        await tester.pumpAndSettle();

        // Known list is preserved and explicitly labelled stale.
        expect(
          find.byKey(const ValueKey('overlay-device-srv-1')),
          findsOneWidget,
        );
        expect(find.textContaining('IP 10.88.0.3'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('overlay-devices-stale')),
          findsOneWidget,
        );
        expect(find.textContaining('已过期、未更新'), findsOneWidget);
        expect(find.text('暂无可显示的设备'), findsNothing);
      },
    );

    testWidgets(
      'native success with devices: [] replaces prior list as authoritative empty',
      (tester) async {
        var nowEmpty = false;
        final channel = FakeOverlayChannel();
        channel.onOverlayProfilesCall = (_) => OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
          devices: nowEmpty
              ? const []
              : const [
                  OverlayDeviceSummary(
                    deviceId: 'srv-1',
                    virtualIp: '10.88.0.3',
                  ),
                ],
        );
        await pumpPanel(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(_profile()),
        );
        expect(
          find.byKey(const ValueKey('overlay-device-srv-1')),
          findsOneWidget,
        );

        nowEmpty = true;
        await tester.tap(find.byKey(const ValueKey('overlay-refresh')));
        await tester.pumpAndSettle();

        expect(find.text('暂无可显示的设备'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('overlay-devices-stale')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'first-load failure does not fake devices and reports no update',
      (tester) async {
        final channel = FakeOverlayChannel()
          ..onOverlayProfilesCall = (_) => const OverlayChannelResult(
            state: OverlayConnectionState.error,
            ok: false,
            code: 'bootstrap_missing',
            message: 'bootstrap missing',
            configured: false,
            devices: [],
          );
        await pumpPanel(
          tester,
          channel: channel,
          store: MemoryOverlayProfileStore(_profile()),
        );
        expect(find.text('暂无可显示的设备'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('overlay-devices-stale')),
          findsNothing,
        );
        expect(find.textContaining('设备列表刷新失败，暂无更新后的数据'), findsOneWidget);
      },
    );
  });
}
