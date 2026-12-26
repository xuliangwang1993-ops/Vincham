import 'dart:convert';

import 'package:http/http.dart' as http;

import '../platform/trusted_capture_channel.dart';

/// In-memory holder for the backend-issued voice session token.
///
/// Never persisted to disk and never printed to logs.
class VinChamVoiceSession {
  VinChamVoiceSession._();

  static final VinChamVoiceSession instance = VinChamVoiceSession._();

  String? bearerToken;
}

/// Thin client for the SoundTitle.aug backend `/api/state` and `/api/ingest`.
class VinChamVoiceApi {
  VinChamVoiceApi({http.Client? client, this.bearerToken, Uri? baseUri})
    : httpClient = client,
      _baseUri = baseUri ?? Uri.parse('https://aug.soundtitle.org');

  final http.Client? httpClient;
  final String? bearerToken;
  final Uri _baseUri;

  String? get _effectiveToken =>
      bearerToken ?? VinChamVoiceSession.instance.bearerToken;

  Map<String, String> _headers({bool jsonBody = false}) {
    final token = _effectiveToken;
    return {
      if (jsonBody) 'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  /// Returns the server-computed `state` map, or `null` on 401/network error.
  /// Never fabricates `passed`, `connected`, or sample counts locally.
  Future<Map<String, dynamic>?> fetchState() async {
    final client = httpClient ?? http.Client();
    try {
      final res = await client.get(
        _baseUri.resolve('/api/state'),
        headers: _headers(),
      );
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body);
      if (body is Map && body['ok'] == true && body['state'] is Map) {
        return Map<String, dynamic>.from(body['state'] as Map);
      }
      return null;
    } on Object {
      return null;
    } finally {
      if (httpClient == null) client.close();
    }
  }

  /// Maps a native [VoiceSamplePayload] to the backend ingest contract.
  static Map<String, dynamic> sampleToIngestBody(VoiceSamplePayload sample) {
    return {
      'embedding': sample.embedding,
      'dim': sample.embedding.length,
      'backend': sample.embeddingVersion,
      'duration_s': sample.durationS,
      'voiced_s': sample.voicedS,
      'snr_db': sample.snrDb,
      'source': sample.source,
      'prompt_id': sample.promptId,
      'original_sample_rate_hz': sample.originalSampleRateHz,
      'quantization_bits': sample.quantizationBits,
      'vad_result': sample.vadResult.toJson(),
    };
  }

  /// Direct ingest call (Bearer path); WebView pages normally use same-origin JS.
  Future<Map<String, dynamic>> ingestSample(
    Map<String, dynamic> body,
  ) async {
    final client = httpClient ?? http.Client();
    try {
      final res = await client.post(
        _baseUri.resolve('/api/ingest'),
        headers: _headers(jsonBody: true),
        body: jsonEncode(body),
      );
      final decoded = jsonDecode(res.body);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return {'ok': false, 'status_code': res.statusCode};
    } finally {
      if (httpClient == null) client.close();
    }
  }

  void dispose() => httpClient?.close();
}
