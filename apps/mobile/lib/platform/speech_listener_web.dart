import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

JSObject? _ctor() {
  final w = web.window as JSObject;
  final a = w.getProperty<JSAny?>('SpeechRecognition'.toJS);
  if (a != null && a.isA<JSFunction>()) return a as JSObject;
  final b = w.getProperty<JSAny?>('webkitSpeechRecognition'.toJS);
  if (b != null && b.isA<JSFunction>()) return b as JSObject;
  return null;
}

/// True when the browser exposes the Web Speech API (Chrome/Edge/Safari).
bool get speechRecognitionSupported => _ctor() != null;

/// Listens for one utterance and returns the transcript, or null.
/// The browser asks the user for microphone permission.
Future<String?> listenOnce({String lang = 'zh-CN'}) async {
  final ctor = _ctor();
  if (ctor == null) return null;
  final rec = (ctor as JSFunction).callAsConstructor<JSObject>();
  rec.setProperty('lang'.toJS, lang.toJS);
  rec.setProperty('interimResults'.toJS, false.toJS);
  rec.setProperty('maxAlternatives'.toJS, 1.toJS);
  rec.setProperty('continuous'.toJS, false.toJS);
  final completer = Completer<String?>();
  String? transcript;
  rec.setProperty(
    'onresult'.toJS,
    ((JSObject event) {
      try {
        final results = event.getProperty<JSObject>('results'.toJS);
        final first = results.getProperty<JSObject>(0.toJS);
        final alt = first.getProperty<JSObject>(0.toJS);
        transcript = alt.getProperty<JSString>('transcript'.toJS).toDart;
      } on Object {
        transcript = null;
      }
    }).toJS,
  );
  rec.setProperty(
    'onerror'.toJS,
    ((JSObject _) {
      if (!completer.isCompleted) completer.complete(null);
    }).toJS,
  );
  rec.setProperty(
    'onend'.toJS,
    ((JSObject _) {
      if (!completer.isCompleted) completer.complete(transcript);
    }).toJS,
  );
  try {
    rec.callMethod<JSAny?>('start'.toJS);
  } on Object {
    return null;
  }
  return completer.future.timeout(
    const Duration(seconds: 15),
    onTimeout: () {
      try {
        rec.callMethod<JSAny?>('stop'.toJS);
      } on Object {
        // ignore
      }
      return transcript;
    },
  );
}
