import 'dart:convert';

import '../platform/local_fs.dart';
import '../platform/support_dir.dart';
import 'overlay_channel.dart';

/// Local reference to the protected overlay profile kept by the platform.
///
/// Only the `profileId` (and display metadata) is stored here. The WireGuard
/// profile with key material lives in the iOS Keychain; Dart never reads,
/// writes, or forwards a private key. A file that contains key fields is
/// treated as invalid and ignored.
abstract class OverlayProfileStore {
  Future<OverlayProfileConfig?> read();
  Future<void> save(OverlayProfileConfig config);
  String get description;
}

class FileOverlayProfileStore implements OverlayProfileStore {
  const FileOverlayProfileStore();

  static const String _fileName = 'overlay-profile.json';

  @override
  String get description => 'soundtitle/$_fileName';

  Future<String> _path() async =>
      '${await applicationSupportPath()}/soundtitle/$_fileName';

  @override
  Future<OverlayProfileConfig?> read() async {
    try {
      final path = await _path();
      if (!await LocalFs.exists(path)) return null;
      final raw = jsonDecode(await LocalFs.readAsString(path));
      return decodeOverlayProfile(raw);
    } on Object {
      return null;
    }
  }

  @override
  Future<void> save(OverlayProfileConfig config) async {
    final path = await _path();
    await LocalFs.writeAsStringAtomic(path, jsonEncode(config.toJson()));
  }
}

class MemoryOverlayProfileStore implements OverlayProfileStore {
  MemoryOverlayProfileStore([this._config]);
  OverlayProfileConfig? _config;

  /// Raw JSON that was last saved, for tests.
  String? lastSavedJson;

  @override
  String get description => 'memory';

  @override
  Future<OverlayProfileConfig?> read() async => _config;

  @override
  Future<void> save(OverlayProfileConfig config) async {
    _config = config;
    lastSavedJson = jsonEncode(config.toJson());
  }
}

/// Parses stored profile JSON strictly.
///
/// Returns null when the shape is wrong, `profileId` is not a valid
/// identifier, or the file carries key material (which Dart must not handle).
OverlayProfileConfig? decodeOverlayProfile(Object? raw) {
  if (raw is! Map) return null;
  final map = Map<String, dynamic>.from(raw);
  for (final forbidden in const [
    'privateKey',
    'private_key',
    'preSharedKey',
    'pre_shared_key',
  ]) {
    if (map.containsKey(forbidden)) return null;
  }
  final config = OverlayProfileConfig.fromJson(map);
  if (!config.isValid) return null;
  if (!RegExp(r'^[A-Za-z0-9._-]{1,128}$').hasMatch(config.profileId)) {
    return null;
  }
  return config;
}
