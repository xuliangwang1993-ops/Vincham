import 'dart:io';

/// dart:io implementation. Behaviour is identical to the previous inline
/// File/Directory calls.
abstract final class LocalFs {
  /// True when files live in browser storage instead of a real file system.
  static const bool isBrowserStorage = false;

  static Future<bool> exists(String path) => File(path).exists();

  static Future<String> readAsString(String path) => File(path).readAsString();

  /// Creates parent directories, then writes [contents] through a flushed
  /// temporary file and an atomic rename (same as the previous stores).
  static Future<void> writeAsStringAtomic(String path, String contents) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(contents, flush: true);
    await tmp.rename(file.path);
  }

  /// Creates an empty file, failing if it already exists.
  static Future<void> createExclusive(String path) =>
      File(path).create(exclusive: true);

  static Future<void> writeAsString(String path, String contents) =>
      File(path).writeAsString(contents, flush: true);

  static Future<void> delete(String path) => File(path).delete();

  /// Creates [path] and any missing parents.
  static Future<void> createDirectory(String path) async {
    await Directory(path).create(recursive: true);
  }
}
