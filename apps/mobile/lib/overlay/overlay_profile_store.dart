import 'dart:convert';

import '../platform/local_fs.dart';
import '../platform/support_dir.dart';
import 'overlay_channel.dart';

/// Local reference to the trusted native overlay profile.
///
/// Only a `profileId` identifier pre-provisioned by the trusted native
/// host / pinned trust anchor is stored here. The signed WireGuard profile,
/// device identity keys, WireGuard private key, device session and the
/// one-time enrollment token live only in the iOS Keychain / App Group
/// bootstrap. Dart never reads, stores, displays or forwards any of them.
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

/// Field names that must never appear in the Dart-side profile reference:
/// key material, enrollment token, session credential and device identity.
const List<String> _forbiddenProfileFields = [
  'privateKey',
  'private_key',
  'preSharedKey',
  'pre_shared_key',
  'publicKey',
  'public_key',
  'enrollmentToken',
  'enrollment_token',
  'sessionCredential',
  'session_credential',
  'identity',
  'deviceIdentity',
  'device_identity',
  'authorityPublicKey',
  'authority_public_key',
  'bootstrap',
];

/// Parses the stored profile reference strictly.
///
/// Returns null when the shape is wrong, `profileId` is not a valid
/// identifier, or the file carries key material / token / session fields
/// (which Dart must not handle).
OverlayProfileConfig? decodeOverlayProfile(Object? raw) {
  if (raw is! Map) return null;
  final map = Map<String, dynamic>.from(raw);
  for (final forbidden in _forbiddenProfileFields) {
    if (map.containsKey(forbidden)) return null;
  }
  final config = OverlayProfileConfig.fromJson(map);
  if (!config.isValid) return null;
  if (!RegExp(r'^[A-Za-z0-9._-]{1,128}$').hasMatch(config.profileId)) {
    return null;
  }
  return config;
}
