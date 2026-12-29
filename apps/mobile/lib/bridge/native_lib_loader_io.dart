import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart';

ExternalLibrary? loadBundledNativeLibrary() {
  if (!Platform.isWindows) return null;
  try {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final bundled = File('$exeDir\\soundtitle_core.dll');
    if (bundled.existsSync()) {
      return ExternalLibrary.open(bundled.path);
    }
  } on Object {
    // Fall through to default loader or RemoteCore fallback.
  }
  return null;
}
