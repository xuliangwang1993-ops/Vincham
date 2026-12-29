import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/gate_lock/voice_lock_speech.dart';
import 'package:soundtitle/overlay/overlay_channel.dart';
import 'package:soundtitle/overlay/overlay_channel_client.dart';
import 'package:soundtitle/overlay/overlay_network_api.dart';
import 'package:soundtitle/overlay/overlay_panel.dart';
import 'package:soundtitle/overlay/overlay_profile_store.dart';
import 'package:soundtitle/overlay/overlay_voice.dart';

http.Response _json(Object body, [int code = 200]) => http.Response(
  jsonEncode(body),
  code,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// Fake backend serving the no-session `gate_network` contract from the Rust
/// core. Deliberately does NOT implement discover / relay_state so a call to
/// them shows up as an unknown op.
class FakeOverlayBackend {
  FakeOverlayBackend({this.acls = const []});

  List<Map<String, dynamic>> acls;
  final calls = <String>[];
  final requests = <Map<String, dynamic>>[];

  Map<String, dynamic> get _status => {
    'protocol': kGateNetworkProtocol,
    'connection': 'open',
    'virtual_cidr': '100.64.0.0/10',
    'virtual_gateway': '100.64.0.1',
    'enabled': true,
    'owners': 1,
    'devices': 2,
    'online_devices': 1,
    'revoked_devices': 0,
    'acls': acls.length,
    'heartbeat_ttl_ms': 30000,
  };

  OverlayNetworkApi api() => OverlayNetworkApi(
    baseUri: Uri.parse('http://127.0.0.1:8766'),
    client: MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final op = body['op'] as String;
      calls.add(op);
      if (op == 'gate_network_status') {
        return _json({'ok': true, 'result': _status});
      }
      if (op == 'gate_network') {
        final request = Map<String, dynamic>.from(
          body['args']['request'] as Map,
        );
        requests.add(request);
        expect(request['protocol'], kGateNetworkProtocol);
        if (request['op'] == 'list_acls') {
          return _json({'ok': true, 'result': acls});
        }
        return _json({
          'ok': false,
          'reason': 'not_found',
          'message': 'discover/relay_state not used without a device session',
        });
      }
      return _json({
        'ok': false,
        'error': {'code': 'InvalidInput', 'message': 'unknown op'},
      });
    }),
  );
}

/// Fake `vincham/overlay` channel recording calls.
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

  OverlayChannelResult onConnect;
  OverlayChannelResult onStatus;
  OverlayChannelResult onDisconnect;
  OverlayChannelResult onProvision;
  final calls = <String>[];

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
}

/// Speech fake using the app's existing [VoiceLockSpeech] abstraction.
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

Map<String, dynamic> _acl({
  String id = 'acl-1',
  String from = 'phone',
  String to = 'linux-server',
  String service = 'ssh',
  bool revoked = false,
  bool expired = false,
}) => {
  'acl_id': id,
  'from_device_id': from,
  'to_device_id': to,
  'service': service,
  'created_at_ms': 1767225600000,
  'expires_at_ms': null,
  'expired': expired,
  'revoked': revoked,
};

OverlayProfileConfig _profile([String id = 'gate-1']) =>
    OverlayProfileConfig(profileId: id, displayName: 'Gate 1');

void main() {
  group('OverlayConnectionState / channel result', () {
    test(
      'parses the five allowed states and collapses anything else to error',
      () {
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
        expect(
          OverlayConnectionState.parse(null),
          OverlayConnectionState.error,
        );
      },
    );

    test('configured is only set when the channel returns a bool', () {
      final ok = OverlayChannelResult.fromMap({
        'state': 'disconnected',
        'ok': true,
        'configured': true,
      });
      expect(ok.configured, isTrue);
      final missing = OverlayChannelResult.fromMap({
        'state': 'disconnected',
        'ok': true,
      });
      expect(missing.configured, isNull);
      final wrong = OverlayChannelResult.fromMap({
        'state': 'disconnected',
        'configured': 'yes',
      });
      expect(wrong.configured, isNull);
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

    test('isConnected requires ok, channel and connected state', () {
      expect(
        const OverlayChannelResult(
          state: OverlayConnectionState.connected,
          ok: true,
        ).isConnected,
        isTrue,
      );
      expect(
        const OverlayChannelResult(
          state: OverlayConnectionState.connected,
          ok: false,
        ).isConnected,
        isFalse,
      );
      expect(
        const OverlayChannelResult(
          state: OverlayConnectionState.connecting,
          ok: true,
        ).isConnected,
        isFalse,
      );
    });
  });

  group('MethodChannelOverlay contract', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel(MethodChannelOverlay.channelName);
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            switch (call.method) {
              case 'status':
                return {'state': 'disconnected', 'ok': true};
              case 'connect':
                return {
                  'state': 'connecting',
                  'ok': true,
                  'profileId': (call.arguments as Map)['profileId'],
                };
              case 'disconnect':
                return {'state': 'disconnecting', 'ok': true};
              case 'provision':
                return {
                  'state': 'disconnected',
                  'ok': true,
                  'configured': true,
                  'profileId': (call.arguments as Map)['profileId'],
                };
            }
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('connect sends only profileId, never key material', () async {
      final client = MethodChannelOverlay();
      final r = await client.connect('gate-1');
      expect(r.state, OverlayConnectionState.connecting);
      expect(r.profileId, 'gate-1');
      expect(calls.single.method, 'connect');
      final args = Map<String, dynamic>.from(calls.single.arguments as Map);
      expect(args.keys, ['profileId']);
      expect(args['profileId'], 'gate-1');
    });

    test('disconnect and status take no arguments', () async {
      final client = MethodChannelOverlay();
      final d = await client.disconnect();
      expect(d.state, OverlayConnectionState.disconnecting);
      final s = await client.status();
      expect(s.state, OverlayConnectionState.disconnected);
      expect(calls.map((c) => c.method).toList(), ['disconnect', 'status']);
      expect(calls.every((c) => c.arguments == null), isTrue);
    });

    test(
      'provision sends only profileId and returns state + configured',
      () async {
        final client = MethodChannelOverlay();
        final r = await client.provision('gate-1');
        expect(calls.single.method, 'provision');
        final args = Map<String, dynamic>.from(calls.single.arguments as Map);
        expect(args.keys, ['profileId']);
        expect(args['profileId'], 'gate-1');
        expect(r.state, OverlayConnectionState.disconnected);
        expect(r.configured, isTrue);
      },
    );

    test('provision missing configured is not treated as configured', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            return {'state': 'disconnected', 'ok': true};
          });
      final r = await MethodChannelOverlay().provision('gate-1');
      expect(r.configured, isNull);
    });

    test(
      'provision failure returns explicit code and configured=false',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              return {
                'state': 'error',
                'ok': false,
                'code': 'bootstrap_missing',
                'message': 'no pre-provisioned overlay bootstrap',
                'configured': false,
              };
            });
        final r = await MethodChannelOverlay().provision('gate-1');
        expect(r.state, OverlayConnectionState.error);
        expect(r.configured, isFalse);
        expect(r.code, 'bootstrap_missing');
      },
    );

    test('invalid profileId is rejected before touching the channel', () async {
      final client = MethodChannelOverlay();
      final r = await client.connect('../etc/passwd');
      expect(calls, isEmpty);
      expect(r.code, 'invalid_profile_id');
      expect(r.state, OverlayConnectionState.error);
      final p = await client.provision('bad id');
      expect(calls, isEmpty);
      expect(p.code, 'invalid_profile_id');
      expect(p.configured, isNull);
    });

    test('unknown state string becomes error, not connected', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            return {'state': 'weird', 'ok': true};
          });
      final r = await MethodChannelOverlay().status();
      expect(r.state, OverlayConnectionState.error);
      expect(r.isConnected, isFalse);
    });

    test(
      'missing plugin becomes channel_unavailable for all methods',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        final client = MethodChannelOverlay();
        for (final r in [
          await client.status(),
          await client.connect('gate-1'),
          await client.provision('gate-1'),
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

  group('OverlayNetworkApi (no-session gate_network reuse)', () {
    test(
      'loads status and list_acls only; never relay_state or discover',
      () async {
        final backend = FakeOverlayBackend(acls: [_acl()]);
        final snap = await backend.api().load();

        expect(backend.calls, ['gate_network_status', 'gate_network']);
        expect(backend.requests.map((r) => r['op']).toList(), ['list_acls']);
        expect(backend.requests.single.containsKey('device_id'), isFalse);
        expect(
          backend.requests.single.containsKey('session_credential'),
          isFalse,
        );

        expect(snap.status.gateOpen, isTrue);
        expect(snap.status.virtualCidr, '100.64.0.0/10');
        expect(snap.status.deviceCount, 2);
        expect(snap.acls.single.service, 'ssh');
        final device = snap.devices.single;
        expect(device.deviceId, 'linux-server');
        expect(device.allowsSsh, isTrue);
        expect(device.aclIds, ['acl-1']);
        // No virtual IP / online flag is invented without a device session.
        expect(device.virtualIp, isEmpty);
        expect(device.online, isNull);
      },
    );

    test('revoked ACLs are not listed as authorized devices', () async {
      final backend = FakeOverlayBackend(
        acls: [_acl(id: 'acl-1', revoked: true)],
      );
      final snap = await backend.api().load();
      expect(snap.devices, isEmpty);
      expect(snap.acls.single.active, isFalse);
    });

    test(
      'multiple services for one device collapse into one device entry',
      () async {
        final backend = FakeOverlayBackend(
          acls: [
            _acl(id: 'acl-1', service: 'ssh'),
            _acl(id: 'acl-2', service: 'http'),
          ],
        );
        final snap = await backend.api().load();
        expect(snap.devices.single.deviceId, 'linux-server');
        expect(snap.devices.single.services, ['http', 'ssh']);
        expect(snap.devices.single.aclIds, ['acl-1', 'acl-2']);
      },
    );

    test(
      'backend error is surfaced, never turned into empty success',
      () async {
        final api = OverlayNetworkApi(
          baseUri: Uri.parse('http://127.0.0.1:8766'),
          client: MockClient(
            (req) async => _json({
              'ok': false,
              'error': {'code': 'InvalidInput', 'message': 'unknown operation'},
            }),
          ),
        );
        await expectLater(
          api.load(),
          throwsA(
            isA<OverlayApiException>().having(
              (e) => e.message,
              'message',
              contains('unknown'),
            ),
          ),
        );
      },
    );
  });

  group('Overlay profile store', () {
    test('rejects stored data carrying key material, token or session', () {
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
      expect(decodeOverlayProfile({'profileId': 'bad id'}), isNull);
    });

    test('memory store round-trips only the profileId reference', () async {
      final store = MemoryOverlayProfileStore();
      await store.save(_profile());
      final read = await store.read();
      expect(read?.profileId, 'gate-1');
      expect(store.lastSavedJson, isNot(contains('privateKey')));
      expect(store.lastSavedJson, isNot(contains('Token')));
    });
  });

  group('overlay voice intents', () {
    test('recognizes connect and disconnect', () {
      expect(
        parseOverlayVoiceIntent('连接设备网络').action,
        OverlayVoiceAction.connect,
      );
      expect(
        parseOverlayVoiceIntent('连接 overlay').action,
        OverlayVoiceAction.connect,
      );
      expect(
        parseOverlayVoiceIntent('断开设备网络').action,
        OverlayVoiceAction.disconnect,
      );
      expect(
        parseOverlayVoiceIntent('断开').action,
        OverlayVoiceAction.disconnect,
      );
    });

    test('recognizes SSH to a named device', () {
      final i = parseOverlayVoiceIntent('SSH 到 linux-server');
      expect(i.action, OverlayVoiceAction.ssh);
      expect(i.deviceQuery, 'linux-server');
    });

    test('recognizes revoking an authorization', () {
      final i = parseOverlayVoiceIntent('撤销对 linux-server 的授权');
      expect(i.action, OverlayVoiceAction.revokeAuthorization);
      expect(i.deviceQuery, 'linux-server');
    });

    test('rejects arbitrary shell-like commands', () {
      for (final text in [
        'ssh server && rm -rf /',
        'sudo reboot',
        'curl http://evil.example',
        '连接设备网络; cat /etc/passwd',
      ]) {
        final i = parseOverlayVoiceIntent(text);
        expect(i.action, OverlayVoiceAction.unsupported, reason: text);
        expect(i.reason, isNotEmpty);
      }
    });

    test('unsupported intents explain what is supported', () {
      expect(
        parseOverlayVoiceIntent('帮我订一杯咖啡').action,
        OverlayVoiceAction.unsupported,
      );
      expect(
        parseOverlayVoiceIntent('授权 linux-server').reason,
        contains('手动确认'),
      );
      expect(
        parseOverlayVoiceIntent('').action,
        OverlayVoiceAction.unsupported,
      );
    });
  });

  group('OverlayPanel widget', () {
    Future<void> pump(
      WidgetTester tester, {
      required OverlayChannel channel,
      required OverlayNetworkApi api,
      required OverlayProfileStore store,
      VoiceLockSpeech? speech,
    }) async {
      tester.view.physicalSize = const Size(480, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: OverlayPanel(
                channel: channel,
                api: api,
                profileStore: store,
                speech: speech,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('only ACL-derived devices are shown; no IP is invented', (
      tester,
    ) async {
      final backend = FakeOverlayBackend(acls: [_acl()]);
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        api: backend.api(),
        store: MemoryOverlayProfileStore(_profile()),
      );
      expect(find.byKey(const ValueKey('overlay-panel')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('overlay-network-status')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('overlay-device-linux-server')),
        findsOneWidget,
      );
      expect(find.textContaining('IP 未上报'), findsOneWidget);
      expect(find.textContaining('SSH 已授权'), findsOneWidget);
      expect(find.byKey(const ValueKey('overlay-acl-acl-1')), findsOneWidget);
      // No session calls were made.
      expect(backend.requests.map((r) => r['op']).toList(), ['list_acls']);
    });

    testWidgets('missing profile never shows connected and disables buttons', (
      tester,
    ) async {
      final channel = FakeOverlayChannel(
        onStatus: const OverlayChannelResult(
          state: OverlayConnectionState.connected,
          ok: true,
        ),
      );
      await pump(
        tester,
        channel: channel,
        api: FakeOverlayBackend().api(),
        store: MemoryOverlayProfileStore(),
      );
      expect(find.text('连接状态：未配置（未连接）'), findsOneWidget);
      expect(find.textContaining('已连接'), findsNothing);
      expect(find.byKey(const ValueKey('overlay-no-profile')), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('overlay-connect')))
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
      expect(channel.calls, isEmpty);
    });

    testWidgets(
      'unavailable channel shows 未连接 even if channel claimed connected',
      (tester) async {
        final channel = FakeOverlayChannel(
          onStatus: const OverlayChannelResult(
            state: OverlayConnectionState.connected,
            ok: true,
            channelAvailable: false,
          ),
          onProvision: OverlayChannelResult.unavailable(),
        );
        await pump(
          tester,
          channel: channel,
          api: FakeOverlayBackend().api(),
          store: MemoryOverlayProfileStore(_profile()),
        );
        expect(find.text('连接状态：通道不可用（未连接）'), findsOneWidget);
        expect(find.textContaining('已连接'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('overlay-provision')));
        await tester.pumpAndSettle();
        expect(find.textContaining('未配置'), findsWidgets);
        expect(find.textContaining('已配置'), findsNothing);
      },
    );

    testWidgets(
      'provision passes only profileId and enables connect on configured=true',
      (tester) async {
        final channel = FakeOverlayChannel(
          onProvision: const OverlayChannelResult(
            state: OverlayConnectionState.disconnected,
            ok: true,
            configured: true,
          ),
        );
        await pump(
          tester,
          channel: channel,
          api: FakeOverlayBackend().api(),
          store: MemoryOverlayProfileStore(_profile('gate-9')),
        );
        await tester.tap(find.byKey(const ValueKey('overlay-provision')));
        await tester.pumpAndSettle();
        expect(channel.calls, contains('provision:gate-9'));
        expect(find.textContaining('已配置'), findsOneWidget);
        expect(find.textContaining('原生配置已就绪'), findsOneWidget);
        final connect = tester.widget<FilledButton>(
          find.byKey(const ValueKey('overlay-connect')),
        );
        expect(connect.onPressed, isNotNull);
      },
    );

    testWidgets('provision failure shows 未配置 and disables connect', (
      tester,
    ) async {
      final channel = FakeOverlayChannel(
        onProvision: const OverlayChannelResult(
          state: OverlayConnectionState.error,
          ok: false,
          code: 'bootstrap_missing',
          message: 'no pre-provisioned overlay bootstrap',
          configured: false,
        ),
      );
      await pump(
        tester,
        channel: channel,
        api: FakeOverlayBackend().api(),
        store: MemoryOverlayProfileStore(_profile()),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-provision')));
      await tester.pumpAndSettle();
      expect(find.textContaining('未配置'), findsWidgets);
      expect(find.textContaining('bootstrap_missing'), findsNothing);
      expect(
        find.textContaining('no pre-provisioned overlay bootstrap'),
        findsWidgets,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('overlay-connect')))
            .onPressed,
        isNull,
      );
    });

    testWidgets(
      'provision response without configured is not treated as configured',
      (tester) async {
        final channel = FakeOverlayChannel(
          onProvision: const OverlayChannelResult(
            state: OverlayConnectionState.disconnected,
            ok: true,
          ),
        );
        await pump(
          tester,
          channel: channel,
          api: FakeOverlayBackend().api(),
          store: MemoryOverlayProfileStore(_profile()),
        );
        await tester.tap(find.byKey(const ValueKey('overlay-provision')));
        await tester.pumpAndSettle();
        expect(find.textContaining('未配置'), findsWidgets);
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

    testWidgets('connect error from channel is shown truthfully', (
      tester,
    ) async {
      final channel = FakeOverlayChannel(
        onStatus: const OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
        ),
        onConnect: const OverlayChannelResult(
          state: OverlayConnectionState.error,
          ok: false,
          code: 'profile_not_found',
          message: 'no protected overlay profile for this profileId',
        ),
      );
      await pump(
        tester,
        channel: channel,
        api: FakeOverlayBackend().api(),
        store: MemoryOverlayProfileStore(_profile()),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-connect')));
      await tester.pumpAndSettle();
      expect(find.textContaining('连接错误'), findsOneWidget);
      expect(find.textContaining('no protected overlay profile'), findsWidgets);
      // profile_not_found marks the profile as not configured.
      expect(find.textContaining('配置状态：未配置'), findsOneWidget);
    });

    testWidgets(
      'voice transcript flows into intent and requires confirmation',
      (tester) async {
        final speech = ScriptedSpeech(transcript: '连接设备网络');
        final channel = FakeOverlayChannel(
          onStatus: const OverlayChannelResult(
            state: OverlayConnectionState.disconnected,
            ok: true,
          ),
          onProvision: const OverlayChannelResult(
            state: OverlayConnectionState.disconnected,
            ok: true,
            configured: true,
          ),
          onConnect: const OverlayChannelResult(
            state: OverlayConnectionState.connecting,
            ok: true,
          ),
        );
        await pump(
          tester,
          channel: channel,
          api: FakeOverlayBackend().api(),
          store: MemoryOverlayProfileStore(_profile()),
          speech: speech,
        );
        await tester.tap(find.byKey(const ValueKey('overlay-provision')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('overlay-voice')));
        await tester.pumpAndSettle();
        expect(speech.calls, 1);
        expect(find.textContaining('识别到：「连接设备网络」'), findsOneWidget);
        expect(channel.calls.where((c) => c.startsWith('connect')), isEmpty);

        await tester.tap(find.byKey(const ValueKey('overlay-confirm-yes')));
        await tester.pumpAndSettle();
        expect(channel.calls, contains('connect:gate-1'));
        expect(find.text('连接状态：正在连接…'), findsOneWidget);
      },
    );

    testWidgets('voice connect cancellation does nothing', (tester) async {
      final channel = FakeOverlayChannel(
        onProvision: const OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
        ),
      );
      await pump(
        tester,
        channel: channel,
        api: FakeOverlayBackend().api(),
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

    testWidgets('voice when unconfigured refuses before confirmation', (
      tester,
    ) async {
      final channel = FakeOverlayChannel(
        onProvision: const OverlayChannelResult(
          state: OverlayConnectionState.error,
          ok: false,
          code: 'bootstrap_missing',
          message: 'missing',
          configured: false,
        ),
      );
      await pump(
        tester,
        channel: channel,
        api: FakeOverlayBackend().api(),
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: '连接设备网络'),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-provision')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('未配置'), findsWidgets);
      expect(find.byKey(const ValueKey('overlay-confirm-yes')), findsNothing);
      expect(channel.calls.where((c) => c.startsWith('connect')), isEmpty);
    });

    testWidgets('speech unavailable reports reason and falls back to text', (
      tester,
    ) async {
      final channel = FakeOverlayChannel(
        onProvision: const OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
          configured: true,
        ),
      );
      final speech = ScriptedSpeech(sttAvailable: false, message: '此版本未接入语音识别');
      await pump(
        tester,
        channel: channel,
        api: FakeOverlayBackend().api(),
        store: MemoryOverlayProfileStore(_profile()),
        speech: speech,
      );
      await tester.tap(find.byKey(const ValueKey('overlay-provision')));
      await tester.pumpAndSettle();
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
    });

    testWidgets('empty transcript reports and opens text fallback', (
      tester,
    ) async {
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        api: FakeOverlayBackend().api(),
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: '   '),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('没有识别到语音'), findsWidgets);
      expect(
        find.byKey(const ValueKey('overlay-voice-command-field')),
        findsOneWidget,
      );
    });

    testWidgets('speech throwing is reported, not crashed', (tester) async {
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        api: FakeOverlayBackend().api(),
        store: MemoryOverlayProfileStore(_profile()),
        speech: _ThrowingSpeech(),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('语音识别失败'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'voice unsupported command shows recognised text and runs nothing',
      (tester) async {
        final channel = FakeOverlayChannel();
        await pump(
          tester,
          channel: channel,
          api: FakeOverlayBackend().api(),
          store: MemoryOverlayProfileStore(_profile()),
          speech: ScriptedSpeech(transcript: 'ssh server && rm -rf /'),
        );
        await tester.tap(find.byKey(const ValueKey('overlay-voice')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('识别到「ssh server && rm -rf /」'),
          findsOneWidget,
        );
        expect(find.textContaining('不接受任意命令'), findsOneWidget);
        expect(channel.calls.where((c) => c.startsWith('connect')), isEmpty);
        expect(find.byKey(const ValueKey('overlay-confirm-yes')), findsNothing);
      },
    );

    testWidgets('voice SSH to unauthorized device is refused', (tester) async {
      final backend = FakeOverlayBackend(acls: [_acl(service: 'http')]);
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        api: backend.api(),
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: 'SSH 到 linux-server'),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('未获得 SSH 授权'), findsOneWidget);
      expect(find.byKey(const ValueKey('overlay-confirm-yes')), findsNothing);
    });

    testWidgets(
      'voice SSH to authorized device without session IP is truthful',
      (tester) async {
        final backend = FakeOverlayBackend(acls: [_acl()]);
        await pump(
          tester,
          channel: FakeOverlayChannel(),
          api: backend.api(),
          store: MemoryOverlayProfileStore(_profile()),
          speech: ScriptedSpeech(transcript: 'SSH 到 linux-server'),
        );
        await tester.tap(find.byKey(const ValueKey('overlay-voice')));
        await tester.pumpAndSettle();
        expect(find.textContaining('已授权 SSH'), findsOneWidget);
        expect(find.textContaining('虚拟 IP / 端口未上报'), findsOneWidget);
        expect(find.textContaining('ssh://'), findsNothing);
      },
    );

    testWidgets('voice revoke requires confirmation and does not fake revoke', (
      tester,
    ) async {
      final backend = FakeOverlayBackend(acls: [_acl()]);
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        api: backend.api(),
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: '撤销对 linux-server 的授权'),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('这是授权变更'), findsOneWidget);
      expect(find.textContaining('识别到：「撤销对 linux-server 的授权」'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('overlay-confirm-yes')));
      await tester.pumpAndSettle();
      expect(find.textContaining('撤销授权需要在原生设备会话中完成'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('overlay-device-linux-server')),
        findsOneWidget,
      );
    });

    testWidgets('voice revoke cancelled does nothing', (tester) async {
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        api: FakeOverlayBackend(acls: [_acl()]).api(),
        store: MemoryOverlayProfileStore(_profile()),
        speech: ScriptedSpeech(transcript: '撤销对 linux-server 的授权'),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.textContaining('撤销授权需要在原生设备会话中完成'), findsNothing);
    });

    testWidgets('backend failure shows error and does not fake device list', (
      tester,
    ) async {
      final api = OverlayNetworkApi(
        baseUri: Uri.parse('http://127.0.0.1:8766'),
        client: MockClient(
          (req) async => _json({
            'ok': false,
            'error': {
              'code': 'InvalidInput',
              'message': 'unknown operation gate_network_status',
            },
          }),
        ),
      );
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        api: api,
        store: MemoryOverlayProfileStore(_profile()),
      );
      expect(find.byKey(const ValueKey('overlay-api-error')), findsOneWidget);
      expect(find.textContaining('状态不可用'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('overlay-device-linux-server')),
        findsNothing,
      );
    });
  });
}

class _ThrowingSpeech implements VoiceLockSpeech {
  @override
  String get description => 'throwing';

  @override
  Future<SpokenAttempt> capture({String lang = 'zh-CN'}) async {
    throw StateError('mic denied');
  }
}
