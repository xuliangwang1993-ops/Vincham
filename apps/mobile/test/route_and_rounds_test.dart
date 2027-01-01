import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/gate.dart';
import 'package:soundtitle/bridge/generated/key_state.dart' as rust;
import 'package:soundtitle/gate/gate_agent_info.dart';
import 'package:soundtitle/pages/vincham_shell.dart';
import 'package:soundtitle/util/soundtitle_format.dart';

const _readyGate = GateReadiness(
  transportReady: true,
  captureReady: true,
  activeChallenges: 0,
  activeTokens: 0,
  lowRiskDenoiseAllowed: true,
  greenOperationsAllowed: true,
);

typedef _VoiceState = Map<String, dynamic>;

VinChamShell _buildShell({
  rust.KeyState? keyState = rust.KeyState.redDayOne,
  bool ssoAuthenticated = true,
  int initialTab = 0,
  int? requiredRounds = 5,
  bool auditValid = true,
  Future<_VoiceState?> Function()? voiceStatusLoader,
}) {
  return VinChamShell(
    keyState: keyState,
    ssoAuthenticated: ssoAuthenticated,
    initialTab: initialTab,
    requiredRounds: requiredRounds,
    gateReadiness: _readyGate,
    agents: const <GateAgentInfo>[],
    auditValid: auditValid,
    gatePollInterval: Duration.zero,
    voiceStatusLoader: voiceStatusLoader ?? () async => null,
    totpAccountsLoader: () async => const [],
  );
}

Widget _wrapShell({
  rust.KeyState? keyState = rust.KeyState.redDayOne,
  bool ssoAuthenticated = true,
  int initialTab = 0,
  int? requiredRounds = 5,
  bool auditValid = true,
  Future<_VoiceState?> Function()? voiceStatusLoader,
}) {
  return MaterialApp(
    home: _buildShell(
      keyState: keyState,
      ssoAuthenticated: ssoAuthenticated,
      initialTab: initialTab,
      requiredRounds: requiredRounds,
      auditValid: auditValid,
      voiceStatusLoader: voiceStatusLoader,
    ),
  );
}

/// Mirrors the four named routes declared in `lib/app.dart` (`SoundTitleApp`).
/// Note: `SoundTitleApp` currently defines no `onUnknownRoute` / `onGenerateRoute`,
/// so unknown-route fallback is tested with an explicit `onUnknownRoute` handler
/// here rather than silently assuming `SoundTitleApp` already handles it.
Widget _wrapRoutedApp({
  String initialRoute = '/control',
  int? requiredRounds = 5,
  GlobalKey<NavigatorState>? navigatorKey,
  RouteFactory? onUnknownRoute,
}) {
  return MaterialApp(
    navigatorKey: navigatorKey,
    initialRoute: initialRoute,
    routes: {
      '/control': (_) =>
          _buildShell(initialTab: 0, requiredRounds: requiredRounds),
      '/gate': (_) =>
          _buildShell(initialTab: 1, requiredRounds: requiredRounds),
      '/port': (_) =>
          _buildShell(initialTab: 2, requiredRounds: requiredRounds),
      '/settings': (_) =>
          _buildShell(initialTab: 3, requiredRounds: requiredRounds),
    },
    onUnknownRoute: onUnknownRoute,
  );
}

void main() {
  group('Route boundaries', () {
    testWidgets('/control renders Control tab directly', (tester) async {
      await tester.pumpWidget(_wrapRoutedApp(initialRoute: '/control'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0,
      );
      expect(find.text('身份中枢'), findsOneWidget);
    });

    testWidgets('/gate renders Gate tab directly', (tester) async {
      await tester.pumpWidget(_wrapRoutedApp(initialRoute: '/gate'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        1,
      );
    });

    testWidgets('/port renders Port tab directly', (tester) async {
      await tester.pumpWidget(_wrapRoutedApp(initialRoute: '/port'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        2,
      );
    });

    testWidgets('/settings renders Settings tab directly', (tester) async {
      await tester.pumpWidget(_wrapRoutedApp(initialRoute: '/settings'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        3,
      );
      expect(find.text('系统设置'), findsOneWidget);
    });

    testWidgets('unknown route falls back to Control without crashing', (
      tester,
    ) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        _wrapRoutedApp(
          initialRoute: '/control',
          navigatorKey: navigatorKey,
          onUnknownRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => _buildShell(initialTab: 0),
          ),
        ),
      );
      await tester.pumpAndSettle();

      navigatorKey.currentState!.pushNamed('/does-not-exist');
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0,
      );
      expect(find.text('身份中枢'), findsOneWidget);
    });

    testWidgets('initialTab=-1 is clamped to 0 without crashing', (
      tester,
    ) async {
      await tester.pumpWidget(_wrapShell(initialTab: -1));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0,
      );
      expect(find.text('身份中枢'), findsOneWidget);
    });

    testWidgets('initialTab=4 is clamped to 3 without crashing', (
      tester,
    ) async {
      await tester.pumpWidget(_wrapShell(initialTab: 4));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        3,
      );
      expect(find.text('系统设置'), findsOneWidget);
    });
  });

  group('Sampling standard (requiredRounds)', () {
    testWidgets(
      'requiredRounds=5 shows / 5 denominator in Control and homeMeterLabel',
      (tester) async {
        // Pure formatter check matching soundtitle_unit_test.dart style for round=2.
        expect(
          homeMeterLabel(
            state: rust.KeyState.redDayOne,
            isGreen: false,
            enrollmentAvailable: true,
            round: 2,
            requiredRounds: 5,
          ),
          '注册进度 2 / 5',
        );

        // VinChamShell currently does not accept a `round` parameter;
        // _ControlTabState hard-codes `round = state == null ? 0 : 4`.
        await tester.pumpWidget(
          _wrapShell(keyState: rust.KeyState.redDayOne, requiredRounds: 5),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('/ 5'), findsOneWidget);
        expect(find.text('采样 4 / 5 轮'), findsOneWidget);
        final indicator = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        expect(indicator.value, closeTo(4 / 5, 1e-9));
      },
    );

    testWidgets(
      'requiredRounds=null shows 标准未接通 instead of hardcoded 5',
      (tester) async {
        expect(
          homeMeterLabel(
            state: rust.KeyState.redDayOne,
            isGreen: false,
            enrollmentAvailable: true,
            round: 2,
          ),
          '注册进度 2',
        );

        await tester.pumpWidget(
          _wrapShell(
            keyState: rust.KeyState.redDayOne,
            requiredRounds: null,
            voiceStatusLoader: () async => const <String, dynamic>{
              'sample_count': 2,
              'voiced_seconds': 12.3,
            },
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('采样 4 轮（标准未接通）'), findsOneWidget);
        expect(find.text('2 条（标准未接通，12.3s）'), findsOneWidget);
        expect(find.textContaining('标准未接通'), findsWidgets);
        expect(find.textContaining('/ 5'), findsNothing);
      },
    );

    testWidgets(
      'requiredRounds=null settles without infinite progress animation',
      (tester) async {
        await tester.pumpWidget(
          _wrapShell(keyState: rust.KeyState.redDayOne, requiredRounds: null),
        );

        final settled = await tester.pumpAndSettle(
          const Duration(milliseconds: 100),
          EnginePhase.sendSemanticsUpdate,
          const Duration(seconds: 2),
        );
        expect(settled, greaterThan(0));

        final indicator = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        expect(indicator.value, 0);
        expect(indicator.value, isNotNull);
      },
    );

    testWidgets(
      'requiredRounds=0 avoids division by zero and settles with value 0',
      (tester) async {
        await tester.pumpWidget(
          _wrapShell(keyState: rust.KeyState.redDayOne, requiredRounds: 0),
        );
        await tester.pumpAndSettle();

        final indicator = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        expect(indicator.value, 0);
        expect(find.text('采样 4 / 0 轮'), findsOneWidget);
      },
    );
  });
}
