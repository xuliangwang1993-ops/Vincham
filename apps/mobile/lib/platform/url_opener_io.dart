import 'dart:io';

/// Opens [url] with the platform handler (xdg-open / open / start).
bool openExternalUrl(String url) {
  final u = url.trim();
  final uri = Uri.tryParse(u);
  if (uri == null || u.isEmpty) return false;
  try {
    if (Platform.isWindows) {
      Process.start('rundll32', ['url.dll,FileProtocolHandler', u]);
    } else if (Platform.isMacOS) {
      Process.start('open', [u]);
    } else if (Platform.isLinux) {
      Process.start('xdg-open', [u]);
    } else {
      return false; // iOS/Android: no bundled URL launcher yet.
    }
    return true;
  } on Object {
    return false;
  }
}
