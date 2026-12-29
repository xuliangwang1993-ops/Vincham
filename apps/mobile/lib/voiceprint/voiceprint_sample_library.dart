import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../port/port_backend_client.dart';
import '../port/port_session_store.dart';

/// Where a successful voice input came from. Stored with the sample so the
/// voiceprint library can tell entries apart.
enum VoiceprintSampleSource {
  semanticPassword('semantic_password', '语义密码录入'),
  micSemantic('mic_semantic', '麦克风语义录入'),
  voiceCommand('voice_command', '语音指令'),
  listeningTest('listening_test', '听音测试');

  const VoiceprintSampleSource(this.id, this.label);
  final String id;
  final String label;
}

class VoiceprintSampleResult {
  const VoiceprintSampleResult({
    required this.stored,
    required this.duplicate,
    required this.message,
  });

  /// True only when the backend confirmed the sample was written.
  final bool stored;

  /// True when the same utterance was already stored (deduplicated).
  final bool duplicate;
  final String message;

  factory VoiceprintSampleResult.storedOk([String message = '已写入声纹库']) =>
      VoiceprintSampleResult(stored: true, duplicate: false, message: message);

  factory VoiceprintSampleResult.duplicate([String message = '声纹库已有相同样品，未重复写入']) =>
      VoiceprintSampleResult(stored: false, duplicate: true, message: message);

  factory VoiceprintSampleResult.failed(String message) =>
      VoiceprintSampleResult(stored: false, duplicate: false, message: message);
}

/// Writes a successful voice input into the voiceprint sample library.
///
/// Only called after the voice input actually passed (semantic password
/// accepted, voice command executed, listening test matched). A failed input
/// is never stored. The default implementation posts to the Port backend
/// `/api/voiceprint/samples`; when that endpoint is missing it reports the
/// real HTTP status instead of pretending the sample was stored.
abstract class VoiceprintSampleLibrary {
  Future<VoiceprintSampleResult> store({
    required Uint8List? wavBytes,
    required String transcript,
    required VoiceprintSampleSource source,
  });
}

/// Deduplicates by content hash (audio bytes + transcript + source) before
/// forwarding to the real writer, so the same utterance is stored once.
class DedupingVoiceprintSampleLibrary implements VoiceprintSampleLibrary {
  DedupingVoiceprintSampleLibrary(this._inner, {this.maxRemembered = 200});

  final VoiceprintSampleLibrary _inner;
  final int maxRemembered;
  final List<String> _seen = <String>[];

  static String fingerprint(
    Uint8List? wavBytes,
    String transcript,
    VoiceprintSampleSource source,
  ) {
    final digest = sha256.convert([
      ...(wavBytes ?? const <int>[]),
      ...utf8.encode('|${source.id}|${transcript.trim()}'),
    ]);
    return digest.toString();
  }

  @override
  Future<VoiceprintSampleResult> store({
    required Uint8List? wavBytes,
    required String transcript,
    required VoiceprintSampleSource source,
  }) async {
    final fp = fingerprint(wavBytes, transcript, source);
    if (_seen.contains(fp)) {
      return VoiceprintSampleResult.duplicate();
    }
    final result = await _inner.store(
      wavBytes: wavBytes,
      transcript: transcript,
      source: source,
    );
    if (result.stored) {
      _seen.add(fp);
      if (_seen.length > maxRemembered) _seen.removeAt(0);
    }
    return result;
  }
}

/// Port backend writer: POST `/api/voiceprint/samples` (multipart audio +
/// transcript + source). Uses the shared Port session.
class PortBackendVoiceprintSampleLibrary implements VoiceprintSampleLibrary {
  PortBackendVoiceprintSampleLibrary({
    PortSessionStore? session,
    http.Client? httpClient,
    String? baseUrl,
  }) : session = session ?? PortSessionStore.instance,
       _http = httpClient ?? http.Client(),
       baseUrl = (baseUrl ?? PortBackendClient.defaultBaseUrl).replaceAll(
         RegExp(r'/+$'),
         '',
       );

  final PortSessionStore session;
  final http.Client _http;
  final String baseUrl;

  @override
  Future<VoiceprintSampleResult> store({
    required Uint8List? wavBytes,
    required String transcript,
    required VoiceprintSampleSource source,
  }) async {
    if (wavBytes == null || wavBytes.isEmpty) {
      return VoiceprintSampleResult.failed(
        '本次语音没有录音数据，无法写入声纹库（${source.label}）',
      );
    }
    await session.load();
    if (!session.isSignedIn) {
      return VoiceprintSampleResult.failed('未登录 Port，无法写入声纹库');
    }
    final req = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/api/voiceprint/samples'),
    );
    req.headers['Authorization'] = 'Bearer ${session.token}';
    req.fields['transcript'] = transcript.trim();
    req.fields['source'] = source.id;
    req.files.add(
      http.MultipartFile.fromBytes(
        'audio',
        wavBytes,
        filename: 'voiceprint-sample.wav',
      ),
    );
    try {
      final streamed = await _http.send(req);
      final body = await streamed.stream.bytesToString();
      Map<String, dynamic> data = const {};
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map) data = Map<String, dynamic>.from(decoded);
      } on Object {
        // Non-JSON body: fall through to status handling.
      }
      if (streamed.statusCode == 404 || streamed.statusCode == 405) {
        return VoiceprintSampleResult.failed(
          '声纹库写入接口尚未提供（/api/voiceprint/samples 返回 HTTP ${streamed.statusCode}）',
        );
      }
      if (streamed.statusCode == 401 || streamed.statusCode == 403) {
        return VoiceprintSampleResult.failed('Port 会话无效，声纹库未写入');
      }
      if ((streamed.statusCode == 200 || streamed.statusCode == 201) &&
          data['ok'] == true) {
        if (data['duplicate'] == true) {
          return VoiceprintSampleResult.duplicate();
        }
        return VoiceprintSampleResult.storedOk();
      }
      final detail =
          (data['message'] as String?) ??
          (data['error'] as String?) ??
          'HTTP ${streamed.statusCode}';
      return VoiceprintSampleResult.failed('声纹库写入失败：$detail');
    } on Object catch (e) {
      return VoiceprintSampleResult.failed('声纹库写入失败：$e');
    }
  }
}

/// Always reports a concrete reason (tests / platforms without a writer).
class UnavailableVoiceprintSampleLibrary implements VoiceprintSampleLibrary {
  const UnavailableVoiceprintSampleLibrary(this.reason);
  final String reason;

  @override
  Future<VoiceprintSampleResult> store({
    required Uint8List? wavBytes,
    required String transcript,
    required VoiceprintSampleSource source,
  }) async => VoiceprintSampleResult.failed(reason);
}

/// Process-wide writer used by the UI. Dedupes before the Port backend call.
final VoiceprintSampleLibrary voiceprintSampleLibrary =
    DedupingVoiceprintSampleLibrary(PortBackendVoiceprintSampleLibrary());
