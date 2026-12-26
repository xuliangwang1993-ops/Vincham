import 'package:path_provider/path_provider.dart';

Future<String> applicationSupportPath() async =>
    (await getApplicationSupportDirectory()).path;
