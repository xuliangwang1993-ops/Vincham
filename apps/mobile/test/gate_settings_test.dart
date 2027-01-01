import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/generated/gate.dart';
import 'package:soundtitle/bridge/generated/key_state.dart' as rust;
import 'package:soundtitle/gate/gate_agent_info.dart';
import 'package:soundtitle/pages/vincham_shell.dart';
import 'package:soundtitle/platform/settings_store.dart';

Widget _wrapShell({
  rust.KeyState? keyState = rust.KeyState.greenActive,
  bool ssoAuthenticated = true,
  int initialTab = 0,
  Duration gatePollInterval = Duration.zero,
  bool auditValid = true,
  String? settingsPath,
  VoiceSettings? initialSettings,
  Future<void> Function(String path, VoiceSettings settings)? settingsSaver,
}) {
  return MaterialApp(
    home: VinChamShell(
      keyState: keyState,
      ssoAuthenticated: ssoAuthenticated,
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
      settingsPath: settingsPath,
      initialSettings: initialSettings,
      settingsSaver: settingsSaver,
      gatePollInterval: gatePollInterval,
      voiceStatusLoader: () async => null,
      totpAccountsLoader: () async => const [],
    ),
  );
}

void main() {
  group('Gate tab structure', () {
    testWidgets(
      'renders gate-tab, port sections, and gate-authorization',
      (tester) async {
        await tester.pumpWidget(_wrapShell(initialTab: 1));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('gate-tab')), findsOneWidget);

        for (final keyName in const [
          'port-mic-strip',
          'port-connected-services',
          'port-providers',
          'port-custom',
          'gate-authorization',
        ]) {
          final finder = find.byKey(ValueKey(keyName));
          await tester.scrollUntilVisible(
            finder,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(finder, findsOneWidget, reason: 'Expected $keyName in GateTab');
        }
      },
    );

    testWidgets(
      'does not render voice lock controls inside GateTab',
      (tester) async {
        await tester.pumpWidget(_wrapShell(initialTab: 1));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('gate-voice-lock-settings')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('voice-lock-set')), findsNothing);

        // Confirm after scrolling through GateTab as well.
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('gate-authorization')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('gate-voice-lock-settings')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('voice-lock-set')), findsNothing);
      },
    );

    testWidgets(
      'gate polling does not trigger or throw with Duration.zero',
      (tester) async {
        await tester.pumpWidget(
          _wrapShell(
            initialTab: 1,
            gatePollInterval: Duration.zero,
          ),
        );
        await tester.pumpAndSettle();

        await tester.pump(Duration.zero);
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('gate-tab')), findsOneWidget);
      },
    );
  });

  group('Settings tab structure', () {
    testWidgets(
      'renders setting-gate-voice-lock-card containing voice lock controls',
      (tester) async {
        await tester.pumpWidget(
          _wrapShell(
            initialTab: 3,
            initialSettings: VoiceSettings.defaults,
            settingsPath: '/tmp/gate-settings-test.json',
          ),
        );
        await tester.pumpAndSettle();

        final cardFinder = find.byKey(
          const ValueKey('setting-gate-voice-lock-card'),
        );
        await tester.scrollUntilVisible(
          cardFinder,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(cardFinder, findsOneWidget);
        expect(
          find.descendant(
            of: cardFinder,
            matching: find.byKey(const ValueKey('gate-voice-lock-settings')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: cardFinder,
            matching: find.byKey(const ValueKey('voice-lock-set')),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'removed placeholder link and Port login controls are absent',
      (tester) async {
        await tester.pumpWidget(
          _wrapShell(
            initialTab: 3,
            initialSettings: VoiceSettings.defaults,
            settingsPath: '/tmp/gate-settings-test.json',
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('setting-gate-voice-lock-link')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('port-session-passcode')),
          findsNothing,
        );

        // Scroll down to ensure offscreen items also do not contain them.
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('save-settings-button')),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('setting-gate-voice-lock-link')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('port-session-passcode')),
          findsNothing,
        );
      },
    );
  });

  group('Settings save interaction', () {
    testWidgets(
      'scrolls to save-settings-button and invokes injected settingsSaver',
      (tester) async {
        String? savedPath;
        VoiceSettings? savedSettings;
        var calls = 0;

        await tester.pumpWidget(
          _wrapShell(
            initialTab: 3,
            initialSettings: VoiceSettings.defaults,
            settingsPath: '/tmp/gate-settings-test.json',
            settingsSaver: (path, settings) async {
              calls++;
              savedPath = path;
              savedSettings = settings;
            },
          ),
        );
        await tester.pumpAndSettle();

        final saveButton = find.byKey(const ValueKey('save-settings-button'));
        await tester.scrollUntilVisible(
          saveButton,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        await tester.tap(saveButton);
        await tester.pumpAndSettle();

        expect(calls, 1);
        expect(savedPath, '/tmp/gate-settings-test.json');
        expect(savedSettings, isNotNull);
        expect(savedSettings!.voiceThreshold, VoiceSettings.defaults.voiceThreshold);
        expect(
          savedSettings!.livenessThreshold,
          VoiceSettings.defaults.livenessThreshold,
        );
        expect(find.text('已保存到本地'), findsOneWidget);
      },
    );
  });
}
