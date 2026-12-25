import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_gphotos_immich/app.dart';
import 'package:share_gphotos_immich/data/app_state.dart';
import 'package:share_gphotos_immich/data/models.dart';
import 'package:share_gphotos_immich/ui/page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

/// Loads the bundled fonts, so that text has its real size.
Future<void> loadFonts() async {
  for (final (family, files) in const [
    ('Sofia Sans Extra Condensed', ['SofiaSansExtraCondensed-ExtraBold']),
    ('Commissioner', ['Commissioner-Regular', 'Commissioner-SemiBold']),
    ('Noto Emoji', ['NotoEmoji-Medium']),
  ]) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(rootBundle.load('assets/fonts/$f.ttf'));
    }
    await loader.load();
  }
}

/// The whole app on a screen, against imitated services.
class Screen {
  Screen(this.tester, this.cloud, this.phone, this.app, this.secrets);

  final WidgetTester tester;
  final FakeCloud cloud;
  final FakePhone phone;
  final AppState app;
  final FakeSecrets secrets;

  /// Lets files and animations finish. Files need real time.
  Future<void> settle() async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 8)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> tap(Finder what) async {
    await tester.ensureVisible(what);
    await settle();
    await tester.tap(what);
    await settle();
  }

  Future<void> go(String path) async {
    GoRouter.of(tester.element(find.byWidgetPredicate((w) => w is PageBody || w is SafeArea).first)).go(path);
    await settle();
  }

  Future<Pair> pair(String album, {String? google, String? name, bool backfill = false}) async {
    final immich = (await app.immich!.albums()).firstWhere((a) => a.name == album);
    final p = await app.addPair(
      immich: immich,
      auto: google == null ? null : await app.google.createAlbum(google),
      name: name ?? album,
      backfill: backfill,
    );
    while (p.comparing) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return p;
  }
}

Future<Screen> open(
  WidgetTester tester, {
  bool phone = true,
  Size? size,
  bool connected = true,
  bool google = false,
  bool start = true,
  String? location,
  void Function(FakeCloud cloud)? prepare,
  Future<void> Function(Screen s)? arrange,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size ?? (phone ? const Size(360, 740) : const Size(1280, 800));
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final cloud = FakeCloud();
  prepare?.call(cloud);
  final folder = Directory.systemTemp.createTempSync('sgi');
  final fake = FakePhone(folder, cloud), secrets = FakeSecrets();
  final prefs = await SharedPreferences.getInstance();
  AppState make() => AppState(prefs: prefs, phone: fake, client: cloud.client, folder: folder, secrets: secrets);
  // Made in real time as well, or its files would wait for the test's clock.
  late Screen s;
  await tester.runAsync(() async {
    s = Screen(tester, cloud, fake, make(), secrets);
    await s.app.start();
    if (connected) await s.app.connectImmich('https://immich.example.com', key: 'good-key');
    if (google) await s.app.connectGoogle();
    await arrange?.call(s);
    await s.app.library.save();
    if (start) return;
    await s.app.engine.close();
    s = Screen(tester, cloud, fake, make(), secrets);
  });
  await tester.pumpWidget(MainApp(state: s.app, initialLocation: location));
  await s.settle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    s.app.dispose();
    await s.settle();
    folder.deleteSync(recursive: true);
  });
  return s;
}
