import 'lock_fakes.dart';

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/totp_vault.dart';
import 'package:soundtitle/gate_lock/deep_link_lock_queue.dart';
import 'package:soundtitle/gate_lock/voice_lock_controller.dart';
import 'package:soundtitle/gate_lock/voice_lock_store.dart';
import 'package:soundtitle/pages/vincham_shell.dart';
import 'package:soundtitle/port/incoming_verification.dart';
import 'package:soundtitle/port/mic_occupancy.dart';
import 'package:soundtitle/services/gate_hub_client.dart';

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

Future<GateVoiceLockController> unlockedController() async {
  final c = GateVoiceLockController(
    session: mockLockSession(),
    hubSync: TestHub(),
    store: MemoryVoiceLockStore(),
    voiceprint: const MatchedVoiceprint(),
  );
  await c.load();
  return c;
}

Future<void> pumpShell(
  WidgetTester tester, {
  GateHubClient? hub,
  GateVoiceLockController? lock,
}) async {
  tester.view.physicalSize = const Size(480, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final client = hub ?? fakeHub();
  await tester.pumpWidget(
    MaterialApp(
      routes: {
        '/gate-readiness': (_) => const Scaffold(body: Text('readiness route')),
        '/port/verify': (_) => const Scaffold(body: Text('verify route')),
        '/port/import': (_) => const Scaffold(body: Text('import route')),
        '/totp': (_) => const Scaffold(body: Text('totp route')),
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
        voiceLockController: lock,
        totpAccountsLoader: () async => const <TotpAccountSummary>[
          TotpAccountSummary(
            accountId: 'a1',
            issuer: 'Example',
            label: 'alice@example.com',
            algorithm: 'SHA1',
            digits: 6,
            periodMs: 30000,
          ),
        ],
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
    'Gate page shows voice lock, mic bar, services, search and custom connect',
    (tester) async {
      await pumpShell(tester);
      await openTab(tester, 'Gate');

      expect(find.byKey(const ValueKey('gate-tab')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('gate-voice-lock-settings')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('voice-lock-set')), findsOneWidget);
      expect(find.byKey(const ValueKey('port-mic-strip')), findsOneWidget);
      expect(find.byKey(const ValueKey('port-voice-switch')), findsOneWidget);
      expect(find.byKey(const ValueKey('port-mic-reclaim')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('port-connected-services')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('port-service-true-spectral')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('port-provider-search')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('port-providers')), findsOneWidget);
      expect(find.byKey(const ValueKey('port-custom')), findsOneWidget);
      expect(find.byKey(const ValueKey('gate-authorization')), findsOneWidget);
      expect(find.text('查看只读 readiness'), findsOneWidget);

      // Only one services list: the Rust MCP agent list moved to readiness.
      expect(find.text('MCP 桥接 Agent'), findsNothing);
      // No Port login inside the Gate voice lock section.
      expect(find.byKey(const ValueKey('port-session-passcode')), findsNothing);
      expect(find.byKey(const ValueKey('port-session-state')), findsNothing);

      // Order: lock, mic, services, search, custom, authorisation.
      double y(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
      expect(y('gate-voice-lock-settings'), lessThan(y('port-mic-strip')));
      expect(y('port-mic-strip'), lessThan(y('port-connected-services')));
      expect(y('port-connected-services'), lessThan(y('port-providers')));
      expect(y('port-providers'), lessThan(y('port-custom')));
      expect(y('port-custom'), lessThan(y('gate-authorization')));
    },
  );

  testWidgets('Gate page shows a clear Gate Hub 401 state', (tester) async {
    await pumpShell(tester, hub: fakeHub(status: 401));
    await openTab(tester, 'Gate');
    expect(find.byKey(const ValueKey('port-error')), findsOneWidget);
    expect(find.textContaining('Gate Hub 未授权'), findsOneWidget);
    expect(find.textContaining('401'), findsOneWidget);
  });

  testWidgets(
    'Port page keeps code reading and Port login, without mic bar or MCP',
    (tester) async {
      await pumpShell(tester);
      await openTab(tester, 'Port');

      expect(find.text('TOTP 账号'), findsOneWidget);
      expect(find.text('Example · alice@example.com'), findsOneWidget);
      expect(find.text('统一 2FA 核验'), findsOneWidget);
      expect(find.text('扫码 / 截图导入 & OCR'), findsOneWidget);
      expect(find.byKey(const ValueKey('port-login-section')), findsOneWidget);
      expect(find.text('Port 登录'), findsOneWidget);
      expect(find.byKey(const ValueKey('port-session-state')), findsOneWidget);

      expect(find.byKey(const ValueKey('port-mic-strip')), findsNothing);
      expect(find.byKey(const ValueKey('port-voice-switch')), findsNothing);
      expect(find.byKey(const ValueKey('port-mic-reclaim')), findsNothing);
      expect(
        find.byKey(const ValueKey('port-connected-services')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('port-providers')), findsNothing);
      expect(find.byKey(const ValueKey('port-provider-search')), findsNothing);
      expect(find.byKey(const ValueKey('port-custom')), findsNothing);
      expect(find.text('自定义连接'), findsNothing);

      await tester.tap(find.text('统一 2FA 核验'));
      await tester.pumpAndSettle();
      expect(find.text('verify route'), findsOneWidget);
    },
  );

  testWidgets('Setting has no lock UI; its lock tile opens Gate lock section', (
    tester,
  ) async {
    final lock = await unlockedController();
    addTearDown(lock.dispose);
    await pumpShell(tester, lock: lock);
    await openTab(tester, 'Setting');

    expect(
      find.byKey(const ValueKey('setting-gate-voice-lock-link')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('gate-voice-lock-settings')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('voice-lock-set')), findsNothing);
    expect(find.byKey(const ValueKey('voice-lock-threshold')), findsNothing);
    expect(find.byKey(const ValueKey('port-session-passcode')), findsNothing);
    expect(find.byType(Slider), findsNWidgets(2));

    await tester.tap(
      find.byKey(const ValueKey('setting-gate-voice-lock-link')),
    );
    await tester.pumpAndSettle();
    expect(selectedTab(tester), 1);
    expect(
      find.byKey(const ValueKey('gate-voice-lock-settings')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('voice-lock-set')), findsOneWidget);
  });

  group('deep links wait for the gate voice lock', () {
    IncomingVerification link(String id) => IncomingVerification(
      id: id,
      source: IncomingVerificationSource.smsDeepLink,
      receivedAt: DateTime(2026, 12, 29),
    );

    Future<GateVoiceLockController> lockedController() async {
      final c = await unlockedController();
      await c.setPassphrase('今天天气真不错');
      expect(c.isLocked, isTrue);
      return c;
    }

    test('queued while locked, opened in order after unlock', () async {
      final c = await lockedController();
      addTearDown(c.dispose);
      final opened = <String>[];
      final queue = DeepLinkLockQueue(
        controller: c,
        open: (i) => opened.add(i.id),
      );
      addTearDown(queue.dispose);

      queue.handle(link('first'));
      queue.handle(link('second'));
      expect(opened, isEmpty);
      expect(queue.pendingCount, 2);

      final wrong = await c.unlockWithTranscript('不是口令');
      expect(wrong.unlocked, isFalse);
      expect(opened, isEmpty);

      final ok = await c.unlockWithTranscript('今天天气真不错');
      expect(ok.unlocked, isTrue);
      expect(opened, ['first', 'second']);
      expect(queue.pendingCount, 0);

      queue.handle(link('third'));
      expect(opened, ['first', 'second', 'third']);
    });

    test('held until the stored lock state is loaded', () async {
      final c = GateVoiceLockController(
        session: mockLockSession(),
        hubSync: TestHub(),
        store: MemoryVoiceLockStore(),
        voiceprint: const MatchedVoiceprint(),
      );
      addTearDown(c.dispose);
      final opened = <String>[];
      final queue = DeepLinkLockQueue(
        controller: c,
        open: (i) => opened.add(i.id),
      );
      addTearDown(queue.dispose);
      queue.handle(link('cold-start'));
      expect(opened, isEmpty);
      await c.load();
      // Lock not enabled: released once the state is known.
      expect(opened, ['cold-start']);
    });

    test('re-locking keeps later links queued', () async {
      final c = await lockedController();
      addTearDown(c.dispose);
      final opened = <String>[];
      final queue = DeepLinkLockQueue(
        controller: c,
        open: (i) => opened.add(i.id),
      );
      addTearDown(queue.dispose);
      queue.handle(link('a'));
      await c.unlockWithTranscript('今天天气真不错');
      expect(opened, ['a']);
      c.lock();
      queue.handle(link('b'));
      expect(opened, ['a']);
      expect(queue.pendingCount, 1);
    });
  });
}
