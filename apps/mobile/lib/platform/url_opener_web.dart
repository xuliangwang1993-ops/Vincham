import 'package:web/web.dart' as web;

/// Opens [url] in a new browser tab.
bool openExternalUrl(String url) {
  final u = url.trim();
  if (u.isEmpty) return false;
  final uri = Uri.tryParse(u);
  if (uri == null) return false;
  if (uri.hasScheme && uri.scheme != 'http' && uri.scheme != 'https') {
    return false;
  }
  web.window.open(u, '_blank');
  return true;
}
