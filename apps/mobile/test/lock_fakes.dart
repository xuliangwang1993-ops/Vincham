import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:soundtitle/port/port_backend_client.dart';
import 'package:soundtitle/port/port_session_store.dart';
import 'package:soundtitle/gate_lock/voice_lock_controller.dart';
import 'package:soundtitle/gate_lock/voice_lock_voiceprint.dart';

PortSessionStore mockLockSession([http.Client? client]) => PortSessionStore(
  storage: MemoryPortSessionStorage('fixture'),
  client: PortBackendClient(
    httpClient:
        client ??
        MockClient(
          (r) async => http.Response(
            jsonEncode({'ok': true, 'configured': r.method == 'POST'}),
            200,
          ),
        ),
  ),
);

class TestHub implements GateHubLockSync {
  TestHub({this.allow = true});
  final bool allow;
  @override
  Future<void> engageLock({required String reason}) async {}
  @override
  Future<bool> releaseLock({required String unlockGrant}) async =>
      allow && unlockGrant.isNotEmpty;
}

class MatchedVoiceprint implements VoiceLockVoiceprint {
  const MatchedVoiceprint();
  @override
  Future<VoiceprintCheck> check(
    Uint8List? wavBytes, {
    String transcript = '',
  }) async => const VoiceprintCheck(
    VoiceprintOutcome.matched,
    'test',
    unlockGrant: 'fixture',
  );
}
