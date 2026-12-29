/// Cross-platform "jump to the app's page" helper.
library;

export 'url_opener_stub.dart'
    if (dart.library.js_interop) 'url_opener_web.dart'
    if (dart.library.io) 'url_opener_io.dart';
