import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/io_client.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/app_state.dart';
import 'platform/phone.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    for (final (font, file) in const [
      ('Sofia Sans', 'sofiasansextracondensed'),
      ('Commissioner', 'commissioner'),
      ('Noto Emoji', 'notoemoji'),
    ]) {
      yield LicenseEntryWithLineBreaks([font], await rootBundle.loadString('assets/fonts/$file-OFL.txt'));
    }
  });
  final state = AppState(
    prefs: await SharedPreferences.getInstance(),
    phone: AndroidPhone(),
    client: IOClient(HttpClient()..connectionTimeout = const Duration(seconds: 20)),
    folder: await getApplicationSupportDirectory(),
  );
  runApp(MainApp(state: state));
  await state.start();
}
