import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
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

/// Fake backend serving the `gate_network` contract from the Rust core.
class FakeOverlayBackend {
  FakeOverlayBackend({
    this.acls = const [],
    this.discover = const [],
    this.discoverFails = false,
    this.aclRevokeFails = false,
  });

  List<Map<String, dynamic>> acls;
  List<Map<String, dynamic>> discover;
  bool discoverFails;
  bool aclRevokeFails;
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

  OverlayNetworkApi api({OverlayDeviceSession? session}) => OverlayNetworkApi(
    baseUri: Uri.parse('http://127.0.0.1:8766'),
    session: session,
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
        switch (request['op']) {
          case 'list_acls':
            return _json({'ok': true, 'result': acls});
          case 'discover':
            if (discoverFails) {
              return _json({
                'ok': false,
                'reason': 'discovery_denied',
                'message': 'no ACL grants discovery of any device',
              });
            }
            return _json({'ok': true, 'result': discover});
          case 'revoke_acl':
            if (aclRevokeFails) {
              return _json({
                'ok': false,
                'reason': 'permission_denied',
                'message': 'credential is not bound to this device',
              });
            }
            final aclId = request['acl_id'] as String;
            acls = [
              for (final a in acls)
                if (a['acl_id'] == aclId) {...a, 'revoked': true} else a,
            ];
            return _json({
              'ok': true,
              'result': {'revoked': true},
            });
        }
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
  });

  OverlayChannelResult onConnect;
  OverlayChannelResult onStatus;
  OverlayChannelResult onDisconnect;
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

Map<String, dynamic> _discovered() => {
  'device_id': 'linux-server',
  'display_name': 'linux-server',
  'kind': 'server',
  'virtual_ip': '100.64.0.3',
  'online': true,
  'services': [
    {'name': 'ssh', 'protocol': 'ssh', 'port': 22},
    {'name': 'web', 'protocol': 'http', 'port': 8080},
  ],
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

    test('unavailable channel is never connected', () {
      final r = OverlayChannelResult.unavailable();
      expect(r.channelAvailable, isFalse);
      expect(r.state, OverlayConnectionState.error);
      expect(r.ok, isFalse);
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

    test('invalid profileId is rejected before touching the channel', () async {
      final client = MethodChannelOverlay();
      final r = await client.connect('../etc/passwd');
      expect(calls, isEmpty);
      expect(r.code, 'invalid_profile_id');
      expect(r.state, OverlayConnectionState.error);
    });

    test('unknown state string becomes error, not connected', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            return {'state': 'weird', 'ok': true};
          });
      final client = MethodChannelOverlay();
      final r = await client.status();
      expect(r.state, OverlayConnectionState.error);
      expect(r.isConnected, isFalse);
    });

    test('missing plugin becomes channel_unavailable', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      final client = MethodChannelOverlay();
      final r = await client.status();
      expect(r.channelAvailable, isFalse);
      expect(r.code, 'channel_unavailable');
      expect(r.isConnected, isFalse);
    });
  });

  group('OverlayNetworkApi (gate_network reuse)', () {
    test('loads status, ACLs and discovered device IP/SSH', () async {
      final backend = FakeOverlayBackend(
        acls: [_acl()],
        discover: [_discovered()],
      );
      final api = backend.api(
        session: const OverlayDeviceSession(
          deviceId: 'phone-1',
          sessionCredential: 'cred',
        ),
      );
      final snap = await api.load();

      expect(snap.status.gateOpen, isTrue);
      expect(snap.status.virtualCidr, '100.64.0.0/10');
      expect(snap.status.deviceCount, 2);
      expect(snap.acls.single.service, 'ssh');
      expect(snap.devicesFromDiscovery, isTrue);
      final device = snap.devices.single;
      expect(device.deviceId, 'linux-server');
      expect(device.virtualIp, '100.64.0.3');
      expect(device.sshPort, 22);
      expect(device.allowsSsh, isTrue);
      expect(device.aclIds, ['acl-1']);
      expect(backend.calls, [
        'gate_network_status',
        'gate_network',
        'gate_network',
      ]);
      expect(backend.requests.map((r) => r['op']).toList(), [
        'list_acls',
        'discover',
      ]);
    });

    test(
      'discover denial keeps ACL devices without inventing IP or SSH',
      () async {
        final backend = FakeOverlayBackend(acls: [_acl()], discoverFails: true);
        final api = backend.api(
          session: const OverlayDeviceSession(
            deviceId: 'phone-1',
            sessionCredential: 'cred',
          ),
        );
        final snap = await api.load();
        expect(snap.devicesFromDiscovery, isFalse);
        expect(snap.note, contains('discovery_denied'));
        final device = snap.devices.single;
        expect(device.deviceId, 'linux-server');
        expect(device.virtualIp, isEmpty);
        expect(device.sshPort, isNull);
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

    test('revokeAcl requires a session and sends the ACL id', () async {
      final backend = FakeOverlayBackend(acls: [_acl()]);
      final noSession = backend.api();
      await expectLater(
        noSession.revokeAcl('acl-1'),
        throwsA(isA<OverlayApiException>()),
      );

      final api = backend.api(
        session: const OverlayDeviceSession(
          deviceId: 'phone-1',
          sessionCredential: 'cred',
        ),
      );
      await api.revokeAcl('acl-1');
      expect(backend.requests.last['op'], 'revoke_acl');
      expect(backend.requests.last['acl_id'], 'acl-1');
    });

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
    test('rejects stored data that carries key material', () {
      expect(
        decodeOverlayProfile({'profileId': 'gate-1', 'privateKey': 'x'}),
        isNull,
      );
      expect(
        decodeOverlayProfile({'profileId': 'gate-1', 'private_key': 'x'}),
        isNull,
      );
      expect(
        decodeOverlayProfile({'profileId': 'gate-1'})?.profileId,
        'gate-1',
      );
      expect(decodeOverlayProfile({'profileId': 'bad id'}), isNull);
    });

    test('memory store round-trips only the profile reference', () async {
      final store = MemoryOverlayProfileStore();
      await store.save(_profile());
      final read = await store.read();
      expect(read?.profileId, 'gate-1');
      expect(store.lastSavedJson, isNot(contains('privateKey')));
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
        parseOverlayVoiceIntent('打开vincham网络').action,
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
      expect(
        parseOverlayVoiceIntent('关闭 overlay').action,
        OverlayVoiceAction.disconnect,
      );
    });

    test('recognizes SSH to a named device', () {
      final i = parseOverlayVoiceIntent('SSH 到 linux-server');
      expect(i.action, OverlayVoiceAction.ssh);
      expect(i.deviceQuery, 'linux-server');
      final j = parseOverlayVoiceIntent('ssh linux-server');
      expect(j.action, OverlayVoiceAction.ssh);
      expect(j.deviceQuery, 'linux-server');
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
        'ssh server | sh',
      ]) {
        final i = parseOverlayVoiceIntent(text);
        expect(i.action, OverlayVoiceAction.unsupported, reason: text);
        expect(i.reason, isNotEmpty);
      }
    });

    test('unsupported intents explain what is supported', () {
      final i = parseOverlayVoiceIntent('帮我订一杯咖啡');
      expect(i.action, OverlayVoiceAction.unsupported);
      expect(i.reason, contains('未支持'));
      final grant = parseOverlayVoiceIntent('授权 linux-server');
      expect(grant.action, OverlayVoiceAction.unsupported);
      expect(grant.reason, contains('手动确认'));
      expect(
        parseOverlayVoiceIntent('').action,
        OverlayVoiceAction.unsupported,
      );
      expect(
        parseOverlayVoiceIntent('ssh 到').action,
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
      Future<String?> Function()? listen,
      bool Function(String url)? openUrl,
    }) async {
      tester.view.physicalSize = const Size(480, 2400);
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
                listen: listen,
                openUrl: openUrl,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('shows authorized device, IP, SSH, ACL and channel state', (
      tester,
    ) async {
      final backend = FakeOverlayBackend(
        acls: [_acl()],
        discover: [_discovered()],
      );
      final channel = FakeOverlayChannel(
        onStatus: const OverlayChannelResult(
          state: OverlayConnectionState.connected,
          ok: true,
        ),
      );
      await pump(
        tester,
        channel: channel,
        api: backend.api(
          session: const OverlayDeviceSession(
            deviceId: 'phone-1',
            sessionCredential: 'cred',
          ),
        ),
        store: MemoryOverlayProfileStore(_profile()),
      );

      expect(find.byKey(const ValueKey('overlay-panel')), findsOneWidget);
      expect(find.text('连接状态：已连接'), findsOneWidget);
      expect(find.text('配置：gate-1'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('overlay-network-status')),
        findsOneWidget,
      );
      expect(find.textContaining('100.64.0.0/10'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('overlay-device-linux-server')),
        findsOneWidget,
      );
      expect(find.textContaining('IP 100.64.0.3'), findsOneWidget);
      expect(find.textContaining('SSH 100.64.0.3:22'), findsOneWidget);
      expect(find.byKey(const ValueKey('overlay-acl-acl-1')), findsOneWidget);
      expect(find.textContaining('phone → linux-server · ssh'), findsOneWidget);
    });

    testWidgets('missing profile never shows connected and disables connect', (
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
      final connect = tester.widget<FilledButton>(
        find.byKey(const ValueKey('overlay-connect')),
      );
      expect(connect.onPressed, isNull);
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
        );
        await pump(
          tester,
          channel: channel,
          api: FakeOverlayBackend().api(),
          store: MemoryOverlayProfileStore(_profile()),
        );
        expect(find.text('连接状态：通道不可用（未连接）'), findsOneWidget);
        expect(find.textContaining('已连接'), findsNothing);
      },
    );

    testWidgets('connect passes only profileId and reflects returned state', (
      tester,
    ) async {
      final channel = FakeOverlayChannel(
        onStatus: const OverlayChannelResult(
          state: OverlayConnectionState.disconnected,
          ok: true,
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
        store: MemoryOverlayProfileStore(_profile('gate-9')),
      );
      await tester.tap(find.byKey(const ValueKey('overlay-connect')));
      await tester.pumpAndSettle();
      expect(channel.calls, ['status', 'connect:gate-9']);
      expect(find.text('连接状态：正在连接…'), findsOneWidget);
    });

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
      expect(find.textContaining('profile_not_found'), findsNothing);
      expect(find.textContaining('no protected overlay profile'), findsWidgets);
    });

    testWidgets('voice connect requires confirmation before calling channel', (
      tester,
    ) async {
      final channel = FakeOverlayChannel();
      await pump(
        tester,
        channel: channel,
        api: FakeOverlayBackend().api(),
        store: MemoryOverlayProfileStore(_profile()),
        listen: () async => '连接设备网络',
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.text('连接设备网络'), findsWidgets);
      expect(channel.calls.where((c) => c.startsWith('connect')), isEmpty);

      await tester.tap(find.byKey(const ValueKey('overlay-confirm-yes')));
      await tester.pumpAndSettle();
      expect(channel.calls, contains('connect:gate-1'));
    });

    testWidgets(
      'voice SSH opens ssh target for an authorized device only after confirm',
      (tester) async {
        final opened = <String>[];
        final backend = FakeOverlayBackend(
          acls: [_acl()],
          discover: [_discovered()],
        );
        await pump(
          tester,
          channel: FakeOverlayChannel(),
          api: backend.api(
            session: const OverlayDeviceSession(
              deviceId: 'phone-1',
              sessionCredential: 'cred',
            ),
          ),
          store: MemoryOverlayProfileStore(_profile()),
          listen: () async => 'SSH 到 linux-server',
          openUrl: (url) {
            opened.add(url);
            return true;
          },
        );
        await tester.tap(find.byKey(const ValueKey('overlay-voice')));
        await tester.pumpAndSettle();
        expect(opened, isEmpty);
        expect(find.textContaining('100.64.0.3:22'), findsWidgets);
        await tester.tap(find.byKey(const ValueKey('overlay-confirm-yes')));
        await tester.pumpAndSettle();
        expect(opened, ['ssh://100.64.0.3:22']);
      },
    );

    testWidgets('voice SSH to an unauthorized device is refused', (
      tester,
    ) async {
      final opened = <String>[];
      final backend = FakeOverlayBackend(
        acls: [_acl(service: 'http')],
        discover: const [],
      );
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        api: backend.api(
          session: const OverlayDeviceSession(
            deviceId: 'phone-1',
            sessionCredential: 'cred',
          ),
        ),
        store: MemoryOverlayProfileStore(_profile()),
        listen: () async => 'SSH 到 linux-server',
        openUrl: (url) {
          opened.add(url);
          return true;
        },
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      expect(find.textContaining('没有 SSH 授权'), findsOneWidget);
      expect(opened, isEmpty);
    });

    testWidgets(
      'voice unsupported command shows explicit message and runs nothing',
      (tester) async {
        final opened = <String>[];
        final channel = FakeOverlayChannel();
        await pump(
          tester,
          channel: channel,
          api: FakeOverlayBackend().api(),
          store: MemoryOverlayProfileStore(_profile()),
          listen: () async => 'ssh server && rm -rf /',
          openUrl: (url) {
            opened.add(url);
            return true;
          },
        );
        await tester.tap(find.byKey(const ValueKey('overlay-voice')));
        await tester.pumpAndSettle();
        expect(find.textContaining('不接受任意命令'), findsOneWidget);
        expect(channel.calls.where((c) => c.startsWith('connect')), isEmpty);
        expect(opened, isEmpty);
        expect(find.byKey(const ValueKey('overlay-confirm-yes')), findsNothing);
      },
    );

    testWidgets(
      'voice revoke authorization confirms, calls revoke_acl and refreshes',
      (tester) async {
        final backend = FakeOverlayBackend(acls: [_acl()]);
        final channel = FakeOverlayChannel();
        await pump(
          tester,
          channel: channel,
          api: backend.api(
            session: const OverlayDeviceSession(
              deviceId: 'phone-1',
              sessionCredential: 'cred',
            ),
          ),
          store: MemoryOverlayProfileStore(_profile()),
          listen: () async => '撤销对 linux-server 的授权',
        );
        expect(
          find.byKey(const ValueKey('overlay-device-linux-server')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('overlay-voice')));
        await tester.pumpAndSettle();
        expect(find.textContaining('这是授权变更'), findsOneWidget);
        // Nothing revoked until the user confirms.
        expect(backend.requests.where((r) => r['op'] == 'revoke_acl'), isEmpty);
        await tester.tap(find.byKey(const ValueKey('overlay-confirm-yes')));
        await tester.pumpAndSettle();
        expect(
          backend.requests.where((r) => r['op'] == 'revoke_acl'),
          hasLength(1),
        );
        expect(find.text('已撤销对 linux-server 的授权'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('overlay-devices-empty')),
          findsOneWidget,
        );
      },
    );

    testWidgets('voice revoke cancelled does not change authorization', (
      tester,
    ) async {
      final backend = FakeOverlayBackend(acls: [_acl()]);
      await pump(
        tester,
        channel: FakeOverlayChannel(),
        api: backend.api(
          session: const OverlayDeviceSession(
            deviceId: 'phone-1',
            sessionCredential: 'cred',
          ),
        ),
        store: MemoryOverlayProfileStore(_profile()),
        listen: () async => '撤销对 linux-server 的授权',
      );
      await tester.tap(find.byKey(const ValueKey('overlay-voice')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(backend.requests.where((r) => r['op'] == 'revoke_acl'), isEmpty);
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
      expect(find.byKey(const ValueKey('overlay-device-list')), findsNothing);
    });
  });
}
