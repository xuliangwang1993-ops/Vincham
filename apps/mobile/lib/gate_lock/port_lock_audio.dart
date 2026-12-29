import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../port/port_backend_client.dart';
import '../port/port_lock_verify.dart';
import '../port/port_session_store.dart';

/// Sends gate-lock recordings to the Port backend (`/api/lock/verify`) and
/// remembers the latest result so the speech step (Windows transcription) and
/// the voiceprint step of the same unlock attempt share one upload.
class PortLockAudioVerifier {
  PortLockAudioVerifier({
    PortSessionStore? session,
    http.Client? httpClient,
    String? baseUrl,
  }) : session = session ?? PortSessionStore.instance,
       _http = httpClient ?? http.Client(),
       baseUrl = baseUrl ?? PortBackendClient.defaultBaseUrl;

  static final PortLockAudioVerifier instance = PortLockAudioVerifier();

  final PortSessionStore session;
  final http.Client _http;
  final String baseUrl;

  Uint8List? _lastWav;
  PortLockVerifyResult? _lastResult;
  Future<PortLockVerifyResult>? _inFlight;
  Uint8List? _inFlightWav;

  Future<bool> hasSession() async {
    await session.load();
    return session.isSignedIn;
  }

  static bool _sameBytes(Uint8List? a, Uint8List b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  String get _platform {
    if (kIsWeb) return 'web';
    return defaultTargetPlatform.name;
  }

  /// Returns the backend result for [wav], reusing the cached result when the
  /// same recording was already uploaded. Null when there is no Port session.
  Future<PortLockVerifyResult?> verify(
    Uint8List wav, {
    String purpose = 'unlock',
  }) async {
    if (!await hasSession()) return null;
    if (_lastResult != null && _sameBytes(_lastWav, wav)) return _lastResult;
    final pending = _inFlight;
    if (pending != null && _sameBytes(_inFlightWav, wav)) return pending;
    final future = _upload(wav, purpose);
    _inFlight = future;
    _inFlightWav = wav;
    try {
      final r = await future;
      if (r.unauthorized) {
        await session.markExpired();
      }
      // Cache only completed backend answers, so a network failure can retry.
      if (r.httpStatus == 200) {
        _lastWav = wav;
        _lastResult = r;
      }
      return r;
    } finally {
      if (identical(_inFlight, future)) {
        _inFlight = null;
        _inFlightWav = null;
      }
    }
  }

  Future<PortLockVerifyResult> _upload(Uint8List wav, String purpose) =>
      postLockVerify(
        httpClient: _http,
        baseUrl: baseUrl,
        sessionToken: session.token,
        wavBytes: wav,
        purpose: purpose,
        platform: _platform,
      );

  void clearCache() {
    _lastWav = null;
    _lastResult = null;
  }
}
