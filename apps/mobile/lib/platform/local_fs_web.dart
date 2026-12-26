import 'package:web/web.dart' as web;

/// Browser implementation backed by window.localStorage.
///
/// Paths are kept verbatim as key suffixes, so the same logical layout as the
/// native app is preserved. Data stays in this browser profile only.
abstract final class LocalFs {
  static const bool isBrowserStorage = true;

  static const String _prefix = 'soundtitle.fs:';

  static String _key(String path) => '$_prefix$path';

  static web.Storage get _store => web.window.localStorage;

  static Future<bool> exists(String path) async =>
      _store.getItem(_key(path)) != null;

  static Future<String> readAsString(String path) async {
    final value = _store.getItem(_key(path));
    if (value == null) {
      throw StateError('No stored value for $path');
    }
    return value;
  }

  /// localStorage writes are atomic per key, so no temporary key is needed.
  static Future<void> writeAsStringAtomic(String path, String contents) async {
    _store.setItem(_key(path), contents);
  }

  static Future<void> createExclusive(String path) async {
    if (_store.getItem(_key(path)) != null) {
      throw StateError('Already exists: $path');
    }
    _store.setItem(_key(path), '');
  }

  static Future<void> writeAsString(String path, String contents) async {
    _store.setItem(_key(path), contents);
  }

  static Future<void> delete(String path) async {
    _store.removeItem(_key(path));
  }

  /// Directories do not exist in browser storage.
  static Future<void> createDirectory(String path) async {}
}
