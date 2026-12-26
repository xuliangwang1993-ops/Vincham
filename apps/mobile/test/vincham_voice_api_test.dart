import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:soundtitle/platform/trusted_capture_channel.dart';
import 'package:soundtitle/services/vincham_voice_api.dart';

void main() {
  test('fetchState returns null on 401 and never fabricates state', () async {
    final client = MockClient((req) async => http.Response('{"ok":false}', 401));
    final api = VinChamVoiceApi(client: client);
    expect(await api.fetchState(), isNull);
  });

  test('fetchState attaches bearer token from session and returns state', () async {
    VinChamVoiceSession.instance.bearerToken = 'secret-test-token';
    addTearDown(() => VinChamVoiceSession.instance.bearerToken = null);
    final client = MockClient((req) async {
      expect(req.headers['Authorization'], 'Bearer secret-test-token');
      return http.Response(
        '{"ok":true,"state":{"lamp":"bright_green","passed":true,"connected":true}}',
        200,
      );
    });
    final api = VinChamVoiceApi(client: client);
    final state = await api.fetchState();
    expect(state?['lamp'], 'bright_green');
  });

  test('sampleToIngestBody maps bridge fields without extras', () {
    final sample = VoiceSamplePayload.fromJson({
      'embedding': [0.1, 0.2],
      'embedding_version': 'st-acoustic-v1',
      'duration_s': 2.5,
      'voiced_s': 2.0,
      'snr_db': 18.0,
      'source': 'android',
      'prompt_id': 'soundtitle-enroll-v1',
      'original_sample_rate_hz': 48000,
      'quantization_bits': 16,
      'vad_result': {'passed': true},
      'captured_at_ms': 12345,
    });
    final body = VinChamVoiceApi.sampleToIngestBody(sample);
    expect(body['dim'], 2);
    expect(body['backend'], 'st-acoustic-v1');
    expect(body.containsKey('embedding_version'), isFalse);
    expect(body.containsKey('captured_at_ms'), isFalse);
    expect((body['vad_result'] as Map)['passed'], isTrue);
  });
}
