import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/gate.dart';
import 'package:soundtitle/bridge/generated/key_state.dart' as rust;
import 'package:soundtitle/components/field_monitor_card.dart';
import 'package:soundtitle/gate/gate_agent_info.dart';
import 'package:soundtitle/pages/vincham_shell.dart';

Widget _wrapShell({
  required rust.KeyState? keyState,
  required bool ssoAuthenticated,
  int initialTab = 0,
  Duration gatePollInterval = Duration.zero,
  bool auditValid = true,
  String? accountEmail,
  Future<void> Function()? onSignIn,
  Future<void> Function()? onSignOut,
}) {
  return MaterialApp(
    home: VinChamShell(
      keyState: keyState,
      ssoAuthenticated: ssoAuthenticated,
      accountEmail: accountEmail,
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

void main() {
  group('SSO gate (highest priority)', () {
    testWidgets(
      'ssoAuthenticated=false keeps user on Control and disables other 3 tabs',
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
        expect(navBar.destinations.length, 4);
        expect((navBar.destinations[0] as NavigationDestination).enabled, isTrue);
        expect((navBar.destinations[1] as NavigationDestination).enabled, isFalse);
        expect((navBar.destinations[2] as NavigationDestination).enabled, isFalse);
        expect((navBar.destinations[3] as NavigationDestination).enabled, isFalse);

        // Tapping disabled tabs must not switch away from Control.
        await tester.tap(find.text('Gate'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );

        await tester.tap(find.text('Port'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );

        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
          0,
        );
      },
    );

    for (final state in [
      rust.KeyState.redDayOne,
      rust.KeyState.greenActive,
    ]) {
      testWidgets(
        'ssoAuthenticated=true allows entering all 4 tabs under $state',
        (tester) async {
          await tester.pumpWidget(
            _wrapShell(
              keyState: state,
              ssoAuthenticated: true,
              initialTab: 0,
            ),
          );
          await tester.pumpAndSettle();

          final navBar =
              tester.widget<NavigationBar>(find.byType(NavigationBar));
          for (final dest in navBar.destinations) {
            expect((dest as NavigationDestination).enabled, isTrue);
          }

          for (final entry in [(1, 'Gate'), (2, 'Port'), (3, 'Settings'), (0, 'Control')]) {
            await tester.tap(find.text(entry.$2));
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<NavigationBar>(find.byType(NavigationBar))
                  .selectedIndex,
              entry.$1,
            );
          }
        },
      );
    }
  });

  group('Route / initialTab boundaries', () {
    testWidgets('initialTab clamps -1 to 0 and 4 to 3', (tester) async {
      await tester.pumpWidget(
        KeyedSubtree(
          key: const ValueKey('tab-neg1'),
          child: _wrapShell(
            keyState: rust.KeyState.redDayOne,
            ssoAuthenticated: true,
            initialTab: -1,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0,
      );

      await tester.pumpWidget(
        KeyedSubtree(
          key: const ValueKey('tab-4'),
          child: _wrapShell(
            keyState: rust.KeyState.redDayOne,
            ssoAuthenticated: true,
            initialTab: 4,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        3,
      );
    });
  });

  group('Control rendering', () {
    testWidgets('shows key panel and audit warning when auditValid=false',
        (tester) async {
      await tester.pumpWidget(
        _wrapShell(
          keyState: rust.KeyState.redDayOne,
          ssoAuthenticated: true,
          auditValid: false,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('身份中枢'), findsOneWidget);
      expect(find.text('审计链校验未通过：授权保持关闭。'), findsOneWidget);
    });
  });

  group('Settings field monitor entry', () {
    testWidgets('Settings tab shows FieldMonitorEntryTile', (tester) async {
      await tester.pumpWidget(
        _wrapShell(
          keyState: rust.KeyState.redDayOne,
          ssoAuthenticated: true,
          initialTab: 3,
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byType(FieldMonitorEntryTile),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byType(FieldMonitorEntryTile), findsOneWidget);
    });
  });

  group('Account sign-in entry', () {
    testWidgets('signed-out Control shows the 登录账户 entry and calls onSignIn',
        (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _wrapShell(
          keyState: rust.KeyState.redDayOne,
          ssoAuthenticated: false,
          onSignIn: () async => taps++,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('尚未登录'), findsOneWidget);
      expect(find.text('登录账户'), findsOneWidget);

      await tester.tap(find.text('登录账户'));
      await tester.pumpAndSettle();
      expect(taps, 1);
    });

    testWidgets('signed-in Control shows the account and 退出登录 calls onSignOut',
        (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        _wrapShell(
          keyState: rust.KeyState.redDayOne,
          ssoAuthenticated: true,
          accountEmail: 'ops@example.com',
          onSignOut: () async => taps++,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ops@example.com'), findsOneWidget);
      expect(find.text('尚未登录'), findsNothing);

      await tester.tap(find.text('退出登录'));
      await tester.pumpAndSettle();
      expect(taps, 1);
    });
  });
}
