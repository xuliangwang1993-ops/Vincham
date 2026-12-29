import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../platform/local_fs.dart';
import '../platform/support_dir.dart';
import 'port_backend_client.dart';

/// Persistence for the Port session token used by the gate voice lock.
abstract class PortSessionStorage {
  Future<String?> read();
  Future<void> write(String? token);
  String get description;
}

class MemoryPortSessionStorage implements PortSessionStorage {
  MemoryPortSessionStorage([this.value]);
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String? token) async => value = token;

  @override
  String get description => 'memory';
}

/// Platform persistence.
///
/// - Windows: the token is encrypted with DPAPI (bound to the current Windows
///   user, plus app-specific entropy) by the native runner and the ciphertext
///   is kept in app storage. If DPAPI is unavailable the token is kept in
///   memory only, never written in plaintext.
/// - Android / iOS: app-private storage (sandboxed per app).
/// - Web: browser localStorage of this origin.
/// - Other desktops: app support directory.
class PlatformPortSessionStorage implements PortSessionStorage {
  const PlatformPortSessionStorage();

  static const MethodChannel _window = MethodChannel('vincham.port/window');

  bool get _isWindows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  Future<String> _path() async =>
      '${await applicationSupportPath()}/soundtitle/port-session.${_isWindows ? 'dpapi' : 'json'}';

  @override
  Future<String?> read() async {
    try {
      final path = await _path();
      if (!await LocalFs.exists(path)) return null;
      final raw = (await LocalFs.readAsString(path)).trim();
      if (raw.isEmpty) return null;
      if (_isWindows) {
        return await _window.invokeMethod<String>('dpapiUnprotect', {
          'value': raw,
        });
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['token'] is String) {
        return decoded['token'] as String;
      }
      return null;
    } on Object {
      return null;
    }
  }

  @override
  Future<void> write(String? token) async {
    final path = await _path();
    if (token == null || token.isEmpty) {
      try {
        if (await LocalFs.exists(path)) await LocalFs.delete(path);
      } on Object {
        // Ignore.
      }
      return;
    }
    String contents;
    if (_isWindows) {
      String? blob;
      try {
        blob = await _window.invokeMethod<String>('dpapiProtect', {
          'value': token,
        });
      } on Object {
        blob = null;
      }
      if (blob == null || blob.isEmpty) return; // memory only
      contents = blob;
    } else {
      contents = jsonEncode({'v': 1, 'token': token});
    }
    await LocalFs.createDirectory(path.substring(0, path.lastIndexOf('/')));
    await LocalFs.writeAsStringAtomic(path, contents);
  }

  @override
  String get description {
    if (_isWindows) return 'Windows DPAPI 加密存储（绑定当前 Windows 用户）';
    if (kIsWeb) return '浏览器本地存储';
    return '应用私有存储';
  }
}

/// Shared Port session for features outside the Port verify page, such as
/// the gate voice lock (speech-to-text on Windows and the voiceprint check).
class PortSessionStore extends ChangeNotifier {
  PortSessionStore({PortSessionStorage? storage, PortBackendClient? client})
    : storage = storage ?? const PlatformPortSessionStorage(),
      _client = client ?? PortBackendClient();

  static final PortSessionStore instance = PortSessionStore();

  final PortSessionStorage storage;
  final PortBackendClient _client;
  bool _loaded = false;
  Future<void>? _loading;

  bool get isLoaded => _loaded;
  bool get isSignedIn => _client.isAuthenticated;
  String get token => _client.sessionToken;

  /// Client carrying the stored session.
  PortBackendClient get client => _client;

  Future<void> load() {
    if (_loaded) return Future.value();
    return _loading ??= () async {
      final t = await storage.read();
      if (t != null && t.trim().isNotEmpty && !_client.isAuthenticated) {
        _client.setSessionToken(t);
      }
      _loaded = true;
      _loading = null;
      notifyListeners();
    }();
  }

  /// Remembers a session token obtained by logging in to Port.
  Future<void> remember(String token) async {
    final t = token.trim();
    if (t.isEmpty) return;
    _client.setSessionToken(t);
    _loaded = true;
    try {
      await storage.write(t);
    } on Object {
      // Keep the in-memory session even if persistence fails.
    }
    notifyListeners();
  }

  /// Logs in with the Port access passcode and stores the session.
  Future<({bool ok, String message})> login(String passcode) async {
    try {
      final res = await _client.login(passcode);
      if (res.ok && res.sessionToken.isNotEmpty) {
        await remember(res.sessionToken);
      }
      return (ok: res.ok, message: res.message);
    } on Object {
      return (ok: false, message: '无法连接 Port 后端');
    }
  }

  Future<void> signOut() async {
    _client.setSessionToken('');
    try {
      await storage.write(null);
    } on Object {
      // Ignore.
    }
    notifyListeners();
  }

  /// Called when the backend rejects the stored session (HTTP 401).
  Future<void> markExpired() => signOut();
}
