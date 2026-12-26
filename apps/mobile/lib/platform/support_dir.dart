/// Resolves the app support directory.
///
/// Native: path_provider's getApplicationSupportDirectory (unchanged).
/// Web: path_provider has no browser implementation, so a fixed virtual
/// directory name is returned and used as a localStorage key prefix.
library;

export 'support_dir_io.dart'
    if (dart.library.js_interop) 'support_dir_web.dart';
