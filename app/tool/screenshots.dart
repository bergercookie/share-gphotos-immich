// Takes pictures of the main screens, for judging the design by eye.
// Run: just app::screenshots
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/screen.dart';

const _out = 'build/screenshots';
const _sizes = {'phone': Size(390, 844), 'desktop': Size(1360, 860)};

/// A made-up mountain view.
Future<List<int>> _landscape(int seed) async {
  final r = math.Random(seed);
  const w = 900.0, h = 600.0;
  final skies = [
    [const Color(0xFF6CA6CC), const Color(0xFFF3EBD0)],
    [const Color(0xFF3B5173), const Color(0xFFEFA06A)],
    [const Color(0xFF55305F), const Color(0xFFF08B6E)],
    [const Color(0xFF7FB2B4), const Color(0xFFF6DFA8)],
  ];
  final hills = [const Color(0xFF2F5A46), const Color(0xFF4A3438), const Color(0xFF43213F), const Color(0xFF7A5A34)];
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawRect(
      const Rect.fromLTWH(0, 0, w, h),
      Paint()..shader = ui.Gradient.linear(Offset.zero, const Offset(0, h * 0.7), skies[seed % 4]),
    )
    ..drawCircle(Offset(w * (0.45 + r.nextDouble() * 0.3), h * 0.3), 34, Paint()..color = const Color(0xFFFFF4D2));
  for (var layer = 0; layer < 4; layer++) {
    final path = Path()..moveTo(0, h);
    final waves = [for (var i = 1; i < 7; i++) (i * 1.7 + r.nextDouble(), r.nextDouble() * 6, 46 / i)];
    for (var x = 0.0; x <= w; x += 6) {
      final y = waves.fold(h * (0.48 + layer * 0.14), (y, v) => y - math.sin(x / w * v.$1 * 2 + v.$2) * v.$3);
      path.lineTo(x, y);
    }
    path.lineTo(w, h);
    canvas.drawPath(path, Paint()..color = Color.lerp(skies[seed % 4][0], hills[seed % 4], 0.35 + layer * 0.2)!);
  }
  final image = await recorder.endRecording().toImage(w.round(), h.round());
  return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

void main() {
  setUpAll(loadFonts);

  for (final dark in [false, true]) {
    for (final MapEntry(key: size, value: view) in _sizes.entries) {
      testWidgets('$size ${dark ? 'dark' : 'light'}', (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = dark ? Brightness.dark : Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final pictures = (await tester.runAsync(() => Future.wait([for (var i = 0; i < 8; i++) _landscape(i)])))!;

        Future<void> shot(Screen s, String name) async {
          await s.settle();
          final layer = tester.binding.renderViews.single.debugLayer! as OffsetLayer;
          await tester.runAsync(() async {
            final image = await layer.toImage(Offset.zero & view);
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            File('$_out/$name-$size-${dark ? 'dark' : 'light'}.png')
              ..createSync(recursive: true)
              ..writeAsBytesSync(png!.buffer.asUint8List());
          });
        }

        final first = await open(
          tester,
          size: view,
          connected: false,
          prepare: (c) {
            c.pictures = pictures;
            for (final (name, n) in [('Allotment', 4), ('Climbing', 3), ('Crete, September', 9), ('Family', 6)]) {
              c.immichAlbum(name, [for (var i = 0; i < n; i++) 'PXL_20250914_10${name.length}$i.jpg']);
            }
          },
        );
        await shot(first, 'connect');
        await tester.runAsync(() => first.app.connectImmich('https://photos.example.com', key: 'good-key'));
        // The onboarding screen notices the connection when it is built again.
        await tester.pumpWidget(const SizedBox());

        final s = await open(
          tester,
          size: view,
          google: true,
          prepare: (c) {
            c.pictures = pictures;
            for (final (name, n) in [('Allotment', 4), ('Climbing', 3), ('Crete, September', 9), ('Family', 6)]) {
              c.immichAlbum(name, [for (var i = 0; i < n; i++) 'PXL_20250914_10${name.length}$i.jpg']);
            }
          },
          arrange: (s) async {
            await s.pair('Crete, September', google: 'Crete 2025', backfill: true);
            final family = await s.pair('Family', name: 'Family 🎂', backfill: true);
            final climbing = await s.pair('Climbing', google: 'Climbing', backfill: true);
            await s.app.engine.queue([s.phone.photo('PXL_20251224_183015.png', pictures[5])], {family.id});
            await s.app.engine.queue([s.phone.photo('trailer.webm')], {climbing.id});
          },
        );
        final family = s.app.pairs[1].id;
        for (final (name, path) in [
          ('pairs', '/pairs'),
          ('pair', '/pairs/$family'),
          ('new-pair', '/pairs/new'),
          ('hand-over', '/pairs/$family/hand-over'),
          ('activity', '/activity'),
          ('settings', '/settings'),
          ('share-empty', '/share'),
        ]) {
          await s.go(path);
          await shot(s, name);
        }
        s.app.draft.add([
          for (var i = 0; i < 4; i++) s.phone.photo('IMG_$i.png', pictures[i]),
          s.phone.photo('waves.mp4'),
        ]);
        await shot(s, 'share');
        await s.go('/settings');
        await tester.scrollUntilVisible(
          find.text('Check latest version'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await shot(s, 'about');
      });
    }
  }
}
