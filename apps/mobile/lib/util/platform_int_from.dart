/// Builds an FRB PlatformInt64 (int on native, BigInt on web) from an int.
library;

export 'platform_int_from_io.dart'
    if (dart.library.js_interop) 'platform_int_from_web.dart';
