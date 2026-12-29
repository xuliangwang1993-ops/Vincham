/// One-shot speech-to-text for mic voice commands.
library;

export 'speech_listener_stub.dart'
    if (dart.library.js_interop) 'speech_listener_web.dart';
