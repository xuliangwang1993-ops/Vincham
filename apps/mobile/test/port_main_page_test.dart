import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/pages/port_main_page.dart';
import 'package:soundtitle/port/mic_occupancy.dart';
import 'package:soundtitle/port/windows_mic_registry_io.dart';
import 'package:soundtitle/services/gate_hub_client.dart';

class FakeHub {
  String holderId = 'vincham';
  String holderName = 'Vin-Cham';
  final calls = <String>[];
  List<Map<String, dynamic>> apps = [
    {
      'id': 'true-spectral',
      'name': 'True Spectral',
      'kind': 'app',
      'url': 'https://levo.technology/truespectral/',
      'pages': [],
      'mic_capable': true,
      'status': 'connected',
      'online': true,
      'last_error': '',
      'last_heartbeat': '2026-12-28T22:42:44Z',
      'updated_at': '2026-12-28T22:42:45Z',
    },
    {
      'id': 'omx-kernel',
      'name': 'kernel',
      'kind': 'mcp',
      'url': 'https://omb.x-connect.ai/omx/kernel/mcp',
      'mic_capable': false,
      'status': 'connected',
      'online': true,
      'last_error': '',
      'last_heartbeat': '2026-12-28T22:42:43Z',
    },
    {
      'id': 'broken',
      'name': 'Broken Service',
      'kind': 'mcp',
      'url': 'https://example.com/mcp',
      'mic_capable': false,
      'status': 'failed',
      'online': false,
      'last_error': 'probe timeout',
      'last_heartbeat': '',
      'updated_at': '2026-12-28T20:00:00Z',
    },
  ];

  List<Map<String, dynamic>> candidates() => [
    for (final a in apps)
      if (a['mic_capable'] == true && a['status'] == 'connected')
        {
          'id': a['id'],
          'name': a['name'],
          'kind': a['kind'],
          'status': a['status'],
          'last_heartbeat': a['last_heartbeat'],
        },
  ];

  http.Response _json(Object body, [int code = 200]) => http.Response(
    jsonEncode(body),
    code,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  GateHubClient client() => GateHubClient(
    baseUri: Uri.parse('https://omb.x-connect.ai/port-app/hub/'),
    client: MockClient((req) async {
      final path = req.url.path.replaceFirst('/port-app/hub/', '');
      calls.add('${req.method} $path');
      final body = req.body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(req.body) as Map<String, dynamic>;
      switch ('${req.method} $path') {
        case 'GET api/mic':
          return _json({
            'ok': true,
            'holder': {'id': holderId, 'name': holderName, 'updated_at': ''},
            'candidates': candidates(),
          });
        case 'GET api/apps':
          return _json({'ok': true, 'apps': apps});
        case 'GET api/catalog':
          return _json({
            'ok': true,
            'services': [
              {
                'id': 'truecite',
                'name': 'TrueCite',
                'kind': 'app',
                'category': '应用',
                'summary': '法律引用核验平台',
                'url': 'https://truecite.onrender.com/',
                'connected': false,
              },
              {
                'id': 'omx-supabase',
                'name': 'supabase',
                'kind': 'mcp',
                'category': 'MCP',
                'summary': 'OpenMausBot 托管 MCP',
                'url': 'https://omb.x-connect.ai/omx/supabase/mcp',
                'connected': false,
              },
              {
                'id': 'true-spectral',
                'name': 'True Spectral',
                'kind': 'app',
                'category': '应用',
                'connected': true,
              },
            ],
          });
        case 'POST api/mic/assign':
          final id = body['app_id'];
          final app = apps.firstWhere((a) => a['id'] == id);
          holderId = app['id'] as String;
          holderName = app['name'] as String;
          return _json({
            'ok': true,
            'holder': {'id': holderId, 'name': holderName},
            'message': '已把麦克风交给 $holderName',
          });
        case 'POST api/mic/reclaim':
          holderId = 'vincham';
          holderName = 'Vin-Cham';
          return _json({
            'ok': true,
            'holder': {'id': holderId, 'name': holderName},
            'message': 'Vin-Cham 已收回麦克风',
          });
        case 'POST api/voice/resolve':
          final text = '${body['text']}';
          if (text.contains('True Spectral')) {
            holderId = 'true-spectral';
            holderName = 'True Spectral';
            return _json({
              'ok': true,
              'action': 'mic_assign',
              'message': '已把麦克风交给 True Spectral',
            });
          }
          return _json({'ok': false, 'action': 'not_found', 'message': '没找到'});
        case 'POST api/connect':
          calls.add('connect:${body['catalog_id'] ?? body['url']}');
          return _json({
            'ok': true,
            'app': {'status': 'connected'},
          });
      }
      return _json({'ok': false, 'error': 'not_found'}, 404);
    }),
  );
}

Future<void> pumpPort(
  WidgetTester tester,
  FakeHub fake, {
  bool Function(String)? openUrl,
  Future<String?> Function()? listen,
}) async {
  tester.view.physicalSize = const Size(420, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final hub = fake.client();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PortMainPage(
          hub: hub,
          micProvider: HubMicOccupancyProvider(hub),
          pollInterval: Duration.zero,
          openUrl: openUrl ?? (_) => true,
          listen: listen,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('top mic strip lists registered mic apps and highlights holder', (
    tester,
  ) async {
    final fake = FakeHub()
      ..holderId = 'true-spectral'
      ..holderName = 'True Spectral';
    await pumpPort(tester, fake);

    expect(find.byKey(const ValueKey('port-mic-strip')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('port-mic-chip-true-spectral')),
      findsOneWidget,
    );
    // Non mic-capable apps are not in the strip.
    expect(
      find.byKey(const ValueKey('port-mic-chip-omx-kernel')),
      findsNothing,
    );
    final chip = tester.widget<Material>(
      find.byKey(const ValueKey('port-mic-chip-true-spectral')),
    );
    final scheme = Theme.of(
      tester.element(find.byKey(const ValueKey('port-mic-strip'))),
    ).colorScheme;
    expect(chip.color, scheme.primary);
    expect(find.textContaining('网页和 iOS 无法查看'), findsOneWidget);
  });

  testWidgets('closed (disconnected) mic apps disappear from the strip', (
    tester,
  ) async {
    final fake = FakeHub();
    await pumpPort(tester, fake);
    expect(
      find.byKey(const ValueKey('port-mic-chip-true-spectral')),
      findsOneWidget,
    );
    fake.apps[0] = {...fake.apps[0], 'status': 'disconnected', 'online': false};
    await tester.tap(find.byKey(const ValueKey('port-refresh')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('port-mic-chip-true-spectral')),
      findsNothing,
    );
  });

  testWidgets('short tap hands mic over via /api/mic/assign', (tester) async {
    final fake = FakeHub();
    await pumpPort(tester, fake);
    await tester.tap(find.byKey(const ValueKey('port-mic-chip-true-spectral')));
    await tester.pumpAndSettle();
    expect(fake.calls, contains('POST api/mic/assign'));
    expect(fake.holderId, 'true-spectral');
    expect(find.text('已把麦克风交给 True Spectral'), findsOneWidget);
  });

  testWidgets('long press jumps to the app page', (tester) async {
    final fake = FakeHub();
    final opened = <String>[];
    await pumpPort(
      tester,
      fake,
      openUrl: (u) {
        opened.add(u);
        return true;
      },
    );
    await tester.longPress(
      find.byKey(const ValueKey('port-mic-chip-true-spectral')),
    );
    await tester.pumpAndSettle();
    expect(opened, ['https://levo.technology/truespectral/']);
    expect(fake.calls, isNot(contains('POST api/mic/assign')));
  });

  testWidgets('voice command is sent to /api/voice/resolve', (tester) async {
    final fake = FakeHub();
    await pumpPort(tester, fake, listen: () async => '把麦给 True Spectral');
    await tester.tap(find.byKey(const ValueKey('port-voice-switch')));
    await tester.pumpAndSettle();
    expect(fake.calls, contains('POST api/voice/resolve'));
    expect(fake.holderId, 'true-spectral');
  });

  testWidgets('reclaim returns mic to Vin-Cham', (tester) async {
    final fake = FakeHub()
      ..holderId = 'true-spectral'
      ..holderName = 'True Spectral';
    await pumpPort(tester, fake);
    await tester.tap(find.byKey(const ValueKey('port-mic-reclaim')));
    await tester.pumpAndSettle();
    expect(fake.calls, contains('POST api/mic/reclaim'));
    expect(fake.holderId, 'vincham');
  });

  testWidgets('middle lists connected services and flags problems', (
    tester,
  ) async {
    final fake = FakeHub();
    await pumpPort(tester, fake);
    expect(
      find.byKey(const ValueKey('port-connected-services')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('port-service-true-spectral')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('port-service-broken')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('port-service-error-broken')),
      findsOneWidget,
    );
    expect(find.text('probe timeout'), findsOneWidget);
    expect(find.byKey(const ValueKey('port-problem-count')), findsOneWidget);
    expect(find.textContaining('最近心跳'), findsWidgets);
  });

  testWidgets('bottom providers are collapsed, grouped, searchable', (
    tester,
  ) async {
    final fake = FakeHub();
    await pumpPort(tester, fake);
    expect(find.byKey(const ValueKey('port-provider-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('port-provider-truecite')), findsNothing);
    expect(find.byKey(const ValueKey('port-custom-name')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('port-providers-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('port-category-应用')), findsOneWidget);
    expect(find.byKey(const ValueKey('port-category-MCP')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('port-provider-truecite')),
      findsOneWidget,
    );
    // Already-connected catalog entries are not offered again.
    expect(
      find.byKey(const ValueKey('port-provider-true-spectral')),
      findsNothing,
    );

    await tester.enterText(
      find.byKey(const ValueKey('port-provider-search')),
      'supabase',
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('port-provider-omx-supabase')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('port-provider-truecite')), findsNothing);

    // Custom connection is the last section and collapsed by default.
    final providersY = tester
        .getTopLeft(find.byKey(const ValueKey('port-providers')))
        .dy;
    final customY = tester
        .getTopLeft(find.byKey(const ValueKey('port-custom')))
        .dy;
    expect(customY, greaterThan(providersY));
    await tester.tap(find.byKey(const ValueKey('port-custom-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('port-custom-name')), findsOneWidget);
  });

  testWidgets('tapping a provider starts the Gate Hub connection', (
    tester,
  ) async {
    final fake = FakeHub();
    await pumpPort(tester, fake);
    await tester.tap(find.byKey(const ValueKey('port-providers-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('port-provider-truecite')));
    await tester.pumpAndSettle();
    expect(find.textContaining('不是第三方 OAuth 授权'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('port-connect-confirm')));
    await tester.pumpAndSettle();
    expect(fake.calls, contains('connect:truecite'));
    expect(find.text('TrueCite 已连接'), findsOneWidget);
  });

  test('hub provider hides disconnected candidates', () async {
    final fake = FakeHub();
    fake.apps.add({
      'id': 'closed-mic',
      'name': 'Closed Mic',
      'kind': 'app',
      'mic_capable': true,
      'status': 'disconnected',
      'online': false,
    });
    final snap = await HubMicOccupancyProvider(fake.client()).snapshot();
    expect(snap.occupants.map((o) => o.id), isNot(contains('closed-mic')));
    expect(snap.occupants.map((o) => o.id), contains('true-spectral'));
  });

  test('parses Windows ConsentStore microphone usage', () {
    const sample = r'''
HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone
    Value    REG_SZ    Allow

HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\Microsoft.WindowsCamera_8wekyb3d8bbwe
    LastUsedTimeStart    REG_QWORD    0x1db6f0a0b0c0d0e
    LastUsedTimeStop     REG_QWORD    0x0

HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\NonPackaged

HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\NonPackaged\C:#Program Files#Zoom#bin#Zoom.exe
    LastUsedTimeStart    REG_QWORD    0x1db6f0a0b0c0d0e
    LastUsedTimeStop     REG_QWORD    0x1db6f0a0b0c0d0f
''';
    final usage = parseRegQueryOutput(
      sample,
      now: DateTime.utc(2026, 12, 29),
      recentWindow: const Duration(days: 36500),
    );
    expect(usage.length, 2);
    final camera = usage.firstWhere((u) => u.packaged);
    expect(camera.displayName, 'WindowsCamera');
    expect(camera.inUse, isTrue);
    final zoom = usage.firstWhere((u) => !u.packaged);
    expect(zoom.displayName, 'Zoom');
    expect(zoom.inUse, isFalse);
  });
}
