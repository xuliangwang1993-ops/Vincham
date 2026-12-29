/// Speech recognition is not available on this platform.
bool get speechRecognitionSupported => false;

Future<String?> listenOnce({String lang = 'zh-CN'}) async => null;
