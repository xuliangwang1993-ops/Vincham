import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';

import 'native_lib_loader_stub.dart'
    if (dart.library.io) 'native_lib_loader_io.dart' as impl;

/// Loads `soundtitle_core.dll` from the executable directory on Windows when
/// packaged, returning null to fall back to flutter_rust_bridge's default path.
ExternalLibrary? loadBundledNativeLibrary() => impl.loadBundledNativeLibrary();
