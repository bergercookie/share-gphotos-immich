import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/app_state.dart';
import 'platform/photos.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  usePathUrlStrategy();
  LicenseRegistry.addLicense(() async* {
    for (final (font, file) in const [
      ('Sofia Sans', 'sofiasansextracondensed'),
      ('Commissioner', 'commissioner'),
      ('Noto Emoji', 'notoemoji'),
    ]) {
      yield LicenseEntryWithLineBreaks([font], await rootBundle.loadString('assets/fonts/$file-OFL.txt'));
    }
  });
  final state = AppState(prefs: await SharedPreferences.getInstance(), photos: PhotoPlatform());
  runApp(TwofoldApp(state: state));
  await state.start();
}
