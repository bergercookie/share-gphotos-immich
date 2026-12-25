import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_gphotos_immich/data/models.dart';
import 'package:share_gphotos_immich/data/version.dart';
import 'package:share_gphotos_immich/ui/controls.dart';

import 'fakes.dart';
import 'screen.dart';

void main() {
  setUpAll(loadFonts);

  group('connecting Immich', () {
    // Bitwarden fills fields by these hints, and Android only offers both
    // together when they are in one group.
    testWidgets('has autofill hints for password managers', (tester) async {
      await open(tester, connected: false);
      final fields = tester.widgetList<EditableText>(
        find.descendant(of: find.byType(AutofillGroup), matching: find.byType(EditableText)),
      );
      expect(fields.first.autofillHints, contains(AutofillHints.username));
      expect(fields.last.autofillHints, [AutofillHints.password]);
      expect(fields.last.obscureText, isTrue);
      expect(tester.state<AutofillGroupState>(find.byType(AutofillGroup)).autofillClients, hasLength(2));
    });

    testWidgets('accepts a filled-in login and asks to save it', (tester) async {
      final s = await open(tester, connected: false);
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (c) async {
        calls.add('${c.method} ${c.arguments}');
        return null;
      });
      await tester.enterText(find.byType(EditableText).first, 'https://immich.example.com');
      for (final c in tester.state<AutofillGroupState>(find.byType(AutofillGroup)).autofillClients) {
        final hints = c.textInputConfiguration.autofillConfiguration.autofillHints;
        c.autofill(TextEditingValue(text: hints.contains(AutofillHints.password) ? 'secret words' : 'me@example.com'));
      }
      await s.tap(find.byType(FoldButton));
      expect(find.text('Pair two albums'), findsOneWidget);
      expect(s.secrets.values['immich-key'], 'good-key');
      expect(calls, contains('TextInput.finishAutofillContext true'));
    });

    testWidgets('shows the version and what went wrong', (tester) async {
      final s = await open(tester, connected: false);
      expect(find.text('Version $appVersion'), findsOneWidget);
      await tester.enterText(find.byType(EditableText).at(0), 'http://photos.example.com');
      await tester.enterText(find.byType(EditableText).at(1), 'me@example.com');
      await tester.enterText(find.byType(EditableText).at(2), 'wrong');
      await s.tap(find.byType(FoldButton));
      expect(find.textContaining('Use an https address'), findsOneWidget);
    });
  });

  testWidgets('onboarding pairs an existing Google album', (tester) async {
    final s = await open(tester, connected: false, prepare: (c) => c.immichAlbum('Crete', ['a.jpg']));
    await s.tap(find.text('Use an API key'));
    await tester.enterText(find.byType(EditableText).at(0), 'immich.example.com');
    await tester.enterText(find.byType(EditableText).at(1), 'good-key');
    await s.tap(find.byType(FoldButton));
    await s.tap(find.text('Crete'));
    await s.tap(find.text('Pair these albums'));
    final pair = s.app.pairs.single;
    expect((pair.immichName, pair.googleName, pair.handoff), ('Crete', 'Crete', true));
  });

  testWidgets('a new pair can create both albums', (tester) async {
    final s = await open(tester, location: '/pairs/new', google: true);
    await s.tap(find.text('A new album'));
    await tester.enterText(find.byType(EditableText).first, 'Alps');
    await s.tap(find.text('A new album that fills itself'));
    await s.tap(find.text('Pair these albums'));
    expect(s.cloud.immichAlbums.values.single.name, 'Alps');
    expect(s.cloud.googleAlbums.values.single.name, 'Alps');
    expect(s.app.pairs.single.googleId, s.cloud.googleAlbums.keys.single);
  });

  testWidgets('photos for an existing Google album are uploaded, then added by the owner', (tester) async {
    final s = await open(tester, prepare: (c) => c.immichAlbum('Family'), arrange: (s) => s.pair('Family'));
    s.phone.shared.add([s.phone.photo('a.jpg')]);
    await s.settle();
    expect(find.text('Share 1 photo'), findsOneWidget);
    await s.tap(find.text('Share 1 photo'));
    expect(s.phone.handedOff, isEmpty, reason: 'Google Photos may have it already');
    await s.tap(find.text('Upload 1 photo'));
    expect(s.phone.handedOff.single.single, endsWith('a.jpg'));
    await s.tap(find.text('Open Google Photos'));
    expect(s.phone.opened, 1);
    expect(s.app.library.items.single.waiting, isTrue, reason: 'only the owner knows when it is in the album');
    expect(s.cloud.immichAlbums.values.single.assets, hasLength(1));
    await s.tap(find.text('They are in the album'));
    expect(s.app.library.items.single.google.state, DeliveryState.done);
  });

  testWidgets('photos shared while the app starts are not lost', (tester) async {
    final s = await open(
      tester,
      prepare: (c) => c.immichAlbum('Family'),
      arrange: (s) => s.pair('Family'),
      start: false,
    );
    s.phone.shared.add([s.phone.photo('a.jpg')]);
    await s.settle();
    await tester.runAsync(s.app.start);
    await s.settle();
    expect(find.text('Share 1 photo'), findsOneWidget);
  });

  testWidgets('without Google Photos on the phone, it says so', (tester) async {
    final s = await open(tester, prepare: (c) => c.immichAlbum('Family'), arrange: (s) => s.pair('Family'));
    s.phone.googleInstalled = false;
    s.phone.shared.add([s.phone.photo('a.jpg')]);
    await s.settle();
    await s.tap(find.text('Share 1 photo'));
    await s.tap(find.text('Upload 1 photo'));
    expect(find.text('Google Photos is not installed on this phone.'), findsOneWidget);
    expect(s.app.library.items.single.waiting, isTrue);
  });

  testWidgets('settings list the license, creator and source, and check for updates', (tester) async {
    final s = await open(tester, location: '/settings', phone: false);
    for (final t in ['MIT', 'Nikos Koukis', 'bergercookie/share-gphotos-immich']) {
      await tester.scrollUntilVisible(find.text(t), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text(t), findsOneWidget);
    }
    s.cloud.trouble['GET /releases/latest'] = [FakeCloud.error(404)];
    await s.tap(find.text('Check latest version'));
    expect(find.text('This is a development build, so it cannot be compared.'), findsOneWidget);
  });

  testWidgets('disconnecting Immich forgets the key', (tester) async {
    final s = await open(tester, location: '/settings');
    await s.tap(find.text('Disconnect'));
    await s.tap(find.text('Disconnect').last);
    expect(s.secrets.values, isEmpty);
    expect(find.text('Connect Immich'), findsWidgets);
  });

  // Text that does not fit throws in tests, so this also checks the layout.
  for (final phone in [true, false]) {
    for (final scale in [1.0, 1.6]) {
      testWidgets('screens fit, ${phone ? 'phone' : 'tablet'}, text at $scale', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final s = await open(
          tester,
          phone: phone,
          google: true,
          prepare: (c) {
            c
              ..immichAlbum('Crete')
              ..immichAlbum('A rather long album name about our family');
          },
          arrange: (s) async {
            final one = await s.pair('Crete', google: 'Crete');
            final two = await s.pair('A rather long album name about our family');
            await s.app.engine.queue([s.phone.photo('a.jpg'), s.phone.photo('film.webm')], {one.id, two.id});
          },
        );
        final paths = ['/pairs', '/pairs/new', '/activity', '/settings', '/share'];
        for (final p in s.app.pairs) {
          paths.addAll(['/pairs/${p.id}', '/pairs/${p.id}/hand-over']);
        }
        for (final path in paths) {
          await s.go(path);
          expect(tester.takeException(), isNull, reason: path);
        }
      });
    }
  }

  test('the manifest allows internet access and no unprotected backup', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('android.permission.INTERNET'));
    expect(manifest, contains('android:allowBackup="false"'));
  });
}
