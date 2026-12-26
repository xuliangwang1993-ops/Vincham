/// Small text-file facade used by startup and the Vin-Cham settings.
///
/// Native platforms (Android / iOS / desktop) keep using dart:io exactly as
/// before. The browser has no file system, so the web implementation stores
/// the same paths as keys in window.localStorage.
library;

export 'local_fs_io.dart' if (dart.library.js_interop) 'local_fs_web.dart';
