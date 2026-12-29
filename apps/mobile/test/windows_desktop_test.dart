import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:soundtitle/bridge/st_bridge.dart';
import 'package:soundtitle/pages/account_login_page.dart';
import 'package:soundtitle/port/port_native_channels.dart';
import 'package:soundtitle/port/windows_mic_registry_io.dart';

void main() {
  testWidgets(
    'AccountLoginPage renders desktop fallback on Windows without WebView',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await tester.pumpWidget(
          const MaterialApp(home: AccountLoginPage()),
        );
        expect(
          find.textContaining('Windows 桌面版暂不支持应用内 WebView 登录'),
          findsOneWidget,
        );
        expect(find.text('在系统浏览器中打开登录页'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test('parseRegQueryOutput detects active NonPackaged and Packaged mic apps', () {
    final now = DateTime.utc(2026, 12, 29, 2, 0);
    const output = r'''
HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\NonPackaged\C:#Users#rongl#AppData#Local#Zoom#bin#Zoom.exe
    LastUsedTimeStart    REG_QWORD    0x1db5a1000000000
    LastUsedTimeStop    REG_QWORD    0x0

HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\NonPackaged\C:#Program Files#Google#Chrome#Application#chrome.exe
    LastUsedTimeStart    REG_QWORD    0x1db5a1000000000
    LastUsedTimeStop    REG_QWORD    0x1db5a2000000000

HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\Microsoft.WindowsSoundRecorder_8wekyb3d8bbwe
    LastUsedTimeStart    REG_QWORD    0x1db5a1000000000
    LastUsedTimeStop    REG_QWORD    0x0
''';
    final parsed = parseRegQueryOutput(output, now: now);
    final zoom = parsed.firstWhere((e) => e.displayName == 'Zoom');
    expect(zoom.packaged, isFalse);
    expect(zoom.inUse, isTrue);

    final recorder = parsed.firstWhere(
      (e) => e.displayName == 'WindowsSoundRecorder',
    );
    expect(recorder.packaged, isTrue);
    expect(recorder.inUse, isTrue);

    final chrome = parsed.where((e) => e.displayName == 'chrome');
    expect(chrome.every((e) => !e.inUse), isTrue);
  });

  test('PortNativeChannels handles missing plugin gracefully in VM tests', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final start = await PortNativeChannels.startWavRecording();
    expect(start.ok, isFalse);
    final stop = await PortNativeChannels.stopWavRecording();
    expect(stop.ok, isFalse);
    expect(stop.bytes, isEmpty);
    final loc = await PortNativeChannels.getCoarseLocation();
    expect(loc, isEmpty);
  });

  test('StBridge defaults to native FFI mode on non-web VM', () {
    expect(StBridge.forceRemoteCore, isFalse);
    expect(StBridge.usingRemoteCore, isFalse);
  });
}
