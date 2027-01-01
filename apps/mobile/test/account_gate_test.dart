import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/gate.dart';
import 'package:soundtitle/bridge/generated/key_state.dart' as rust;
import 'package:soundtitle/gate/gate_agent_info.dart';
import 'package:soundtitle/pages/vincham_shell.dart';

Widget _wrapShell({
  required rust.KeyState? keyState,
  required bool ssoAuthenticated,
  int initialTab = 0,
  Duration gatePollInterval = Duration.zero,
  bool auditValid = true,
  String? accountEmail,
  int? requiredRounds,
  Future<void> Function()? onSignIn,
  Future<void> Function()? onSignOut,
}) {
  return MaterialApp(
    home: VinChamShell(
      keyState: keyState,
      ssoAuthenticated: ssoAuthenticated,
      accountEmail: accountEmail,
      requiredRounds: requiredRounds,
      onSignIn: onSignIn,
      onSignOut: onSignOut,
      initialTab: initialTab,
      gateReadiness: const GateReadiness(
        transportReady: true,
        captureReady: true,
        activeChallenges: 0,
        activeTokens: 0,
        lowRiskDenoiseAllowed: true,
        greenOperationsAllowed: true,
      ),
      agents: const <GateAgentInfo>[],
      auditValid: auditValid,
      gatePollInterval: gatePollInterval,
      voiceStatusLoader: () async => null,
      totpAccountsLoader: () async => const [],
    ),
  );
}

Future<void> _expectAllFourTabsReachable(WidgetTester tester) async {
  final navBar = tester.widget<NavigationBar>(find.byType(NavigationBar));
  expect(navBar.destinations.length, 4);
  for (final dest in navBar.destinations) {
    expect((dest as NavigationDestination).enabled, isTrue);
  }

  for (final entry in [
    (1, 'Gate'),
    (2, 'Port'),
    (3, 'Settings'),
    (0, 'Control'),
  ]) {
    await tester.tap(find.text(entry.$2));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      entry.$1,
      reason: 'tapping ${entry.$2} should switch selectedIndex to ${entry.$1}',
    );
  }
}

void main() {
  group('SSO gate - unauthenticated', () {
    testWidgets(
      'stays on Control with selectedIndex == 0 even when initialTab is non-zero',
      (tester) async {
        await tester.pumpWidget(
          _wrapShell(
            keyState: rust.KeyState.greenActive,
            ssoAuthenticated: false,
            initialTab: 2,
          ),
        );
        await tester.pumpAndSettle();

        final navBar = tester.widget<NavigationBar>(find.byType(NavigationBar));
        expect(navBar.selectedIndex, 0);
        expect(find.text('身份中枢'), findsOneWidget);
      },
    );

    testWidgets(
      'disables Gate, Port, and Settings destinations while Control stays enabled',
      (tester) async {
        await tester.pumpWidget(
          _wrapShell(
            keyState: rust.KeyState.redDayOne,
            ssoAuthenticated: false,
          ),
        );
        await tester.pumpAndSettle();

        final navBar = tester.widget<NavigationBar>(find.byType(NavigationBar));
        expect(navBar.destinations.length, 4);
        expect((navBar.destinations[0] as NavigationDestination).enabled, isTrue);
        expect((navBar.destinations[1] as NavigationDestination).enabled, isFalse);
        expect((navBar.destinations[2] as NavigationDestination).enabled, isFalse);
        expect((navBar.destinations[3] as NavigationDestination).enabled, isFalse);
      },
    );

    testWidgets(
      'tapping Gate, Port, or Settings does nothing and keeps selectedIndex == 0',
      (tester) async {
        await tester.pumpWidget(
          _wrapShell(
            keyState: rust.KeyState.greenActive,
            ssoAuthenticated: false,
          ),
        );
        await tester.pumpAndSettle();

        for (final label in ['Gate', 'Port', 'Settings']) {
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<NavigationBar>(find.byType(NavigationBar))
                .selectedIndex,
            0,
            reason: 'tapping disabled tab $label must keep selectedIndex at 0',
          );
        }
      },
    );

    testWidgets(
      'shows sign-in banner and invokes onSignIn when tapping 登录账户',
      (tester) async {
        var signInCalls = 0;

        await tester.pumpWidget(
          _wrapShell(
            keyState: rust.KeyState.redDayOne,
            ssoAuthenticated: false,
            onSignIn: () async {
              signInCalls++;
            },
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('尚未登录'), findsOneWidget);
        expect(find.text('登录账户'), findsOneWidget);
        expect(find.text('退出登录'), findsNothing);

        await tester.tap(find.text('登录账户'));
        await tester.pumpAndSettle();

        expect(signInCalls, 1);
      },
    );
  });

  group('SSO gate - authenticated', () {
    testWidgets(
      'shows account email and invokes onSignOut when tapping 退出登录',
      (tester) async {
        var signOutCalls = 0;

        await tester.pumpWidget(
          _wrapShell(
            keyState: rust.KeyState.redDayOne,
            ssoAuthenticated: true,
            accountEmail: 'x@y.com',
            onSignOut: () async {
              signOutCalls++;
            },
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('x@y.com'), findsOneWidget);
        expect(find.text('退出登录'), findsOneWidget);
        expect(find.text('尚未登录'), findsNothing);
        expect(find.text('登录账户'), findsNothing);

        await tester.tap(find.text('退出登录'));
        await tester.pumpAndSettle();

        expect(signOutCalls, 1);
      },
    );

    testWidgets(
      'allows entering all 4 tabs with red key (KeyState.redDayOne)',
      (tester) async {
        await tester.pumpWidget(
          _wrapShell(
            keyState: rust.KeyState.redDayOne,
            ssoAuthenticated: true,
            accountEmail: 'x@y.com',
          ),
        );
        await tester.pumpAndSettle();

        await _expectAllFourTabsReachable(tester);
      },
    );

    testWidgets(
      'allows entering all 4 tabs with green key (KeyState.greenActive)',
      (tester) async {
        await tester.pumpWidget(
          _wrapShell(
            keyState: rust.KeyState.greenActive,
            ssoAuthenticated: true,
            accountEmail: 'x@y.com',
          ),
        );
        await tester.pumpAndSettle();

        await _expectAllFourTabsReachable(tester);
      },
    );

    // Note: rust.KeyState only defines {unregistered, redDayOne, greenActive,
    // suspended, revoked} and VinChamShell has no yellow-key parameter.
    // Yellow shadow-verification maturity ('yellow') only lives in
    // port_backend_client.dart / port_green_key_badge.dart. Verify every
    // remaining KeyState value still lets an authenticated user enter all tabs.
    for (final state in <rust.KeyState?>[
      rust.KeyState.unregistered,
      rust.KeyState.suspended,
      rust.KeyState.revoked,
      null,
    ]) {
      testWidgets(
        'allows entering all 4 tabs under non-green state ${state?.name ?? 'null'}',
        (tester) async {
          await tester.pumpWidget(
            _wrapShell(
              keyState: state,
              ssoAuthenticated: true,
              accountEmail: 'x@y.com',
            ),
          );
          await tester.pumpAndSettle();

          await _expectAllFourTabsReachable(tester);
        },
      );
    }
  });
}
