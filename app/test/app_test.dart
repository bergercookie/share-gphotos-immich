import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:twofold/data/version.dart';
import 'package:twofold/ui/controls.dart';

import 'helpers.dart';

void main() {
  setUpAll(loadFonts);

  group('login', () {
    // Bitwarden on Android fills fields by these hints, and Android only
    // offers both together when they are in one group.
    testWidgets('has autofill hints for password managers', (tester) async {
      await pumpApp(tester, signedIn: false);
      final fields = tester.widgetList<EditableText>(
        find.descendant(of: find.byType(AutofillGroup), matching: find.byType(EditableText)),
      );
      expect([for (final f in fields) f.autofillHints!.single], [AutofillHints.username, AutofillHints.password]);
      expect(fields.last.obscureText, isTrue);
      final group = tester.state<AutofillGroupState>(find.byType(AutofillGroup));
      expect(group.autofillClients, hasLength(2));
    });

    testWidgets('accepts filled-in values and asks to save them', (tester) async {
      final calls = <String>[];
      final t = await pumpApp(tester, signedIn: false);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.textInput, (c) async {
        calls.add('${c.method} ${c.arguments}');
        return null;
      });
      final group = tester.state<AutofillGroupState>(find.byType(AutofillGroup));
      final values = {AutofillHints.username: 'nikos', AutofillHints.password: 'secret words'};
      for (final c in group.autofillClients) {
        final value = values[c.textInputConfiguration.autofillConfiguration.autofillHints.single]!;
        c.autofill(TextEditingValue(text: value));
      }
      await tester.pump();
      await tester.tap(find.byType(FoldButton));
      await tester.pumpAndSettle();
      final login = t.server.requests.firstWhere((r) => r.url.path.endsWith('/auth/login'));
      expect(jsonDecode(login.body), {'username': 'nikos', 'password': 'secret words', 'client': 'app'});
      expect(t.sessions.token, 'a-token');
      expect(find.text('Pairs'), findsWidgets);
      expect(calls, contains('TextInput.finishAutofillContext true'));
    });

    testWidgets('shows the version and what went wrong', (tester) async {
      final t = await pumpApp(tester, signedIn: false);
      expect(find.text('Version $appVersion'), findsOneWidget);
      t.server.on['POST /auth/login'] = (_) => FakeServer.json({
        'error': {'code': 'wrong_login', 'message': 'That username and password do not match'},
      }, 401);
      await tester.enterText(find.byType(EditableText).at(1), 'nikos');
      await tester.enterText(find.byType(EditableText).at(2), 'wrong');
      await tester.tap(find.byType(FoldButton));
      await tester.pumpAndSettle();
      expect(find.text('That username and password do not match'), findsOneWidget);
    });
  });

  testWidgets('without Immich, the app starts with onboarding', (tester) async {
    await pumpApp(tester, server: FakeServer()..immich = false);
    expect(find.text('Connect Immich'), findsWidgets);
  });

  testWidgets('the side navigation shows the version', (tester) async {
    await pumpApp(tester, phone: false);
    expect(find.text('Version $appVersion'), findsOneWidget);
  });

  // Overflowing text throws in tests, so this also checks the layout.
  for (final phone in [true, false]) {
    for (final scale in [1.0, 1.6]) {
      testWidgets('screens fit, ${phone ? 'phone' : 'desktop'}, text at $scale', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final server = FakeServer()
          ..pairs = [
            pairJson(1, 'Crete'),
            pairJson(2, 'A rather long album name about our family', handoff: true, waiting: 2),
            pairJson(3, 'Climbing', failed: 1),
          ]
          ..items = [
            itemJson(1, 1),
            itemJson(2, 2, google: 'manual'),
            itemJson(3, 3, google: 'failed', error: 'Google Photos does not accept this file type'),
          ];
        server.on['GET /links/2/waiting'] = (_) => FakeServer.json([itemJson(2, 2, google: 'manual')]);
        for (final path in [
          '/pairs',
          '/pairs/new',
          '/pairs/1',
          '/pairs/2',
          '/pairs/2/hand-over',
          '/share',
          '/activity',
          '/settings',
        ]) {
          await pumpApp(tester, server: server, location: path, phone: phone);
          expect(tester.takeException(), isNull, reason: path);
          await tester.pumpWidget(const SizedBox());
        }
      });
    }
  }

  group('sharing', () {
    testWidgets('photos shared from another app go to the chosen pairs', (tester) async {
      final server = FakeServer()..pairs = [pairJson(1, 'Crete'), pairJson(2, 'Family', handoff: true)];
      server.on['GET /links/2/waiting'] = (_) => FakeServer.json([itemJson(200, 2, google: 'manual')]);
      final t = await pumpApp(tester, server: server);
      final photo = FakePhoto('IMG_1.jpg');
      t.photos.shared.add([photo]);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Family'));
      await tester.pumpAndSettle();
      expect(photo.sentTo, isNull);
      await tester.ensureVisible(find.byType(FoldButton));
      await tester.tap(find.byType(FoldButton));
      await tester.pumpAndSettle();
      expect(photo.sentTo, [2]);
      expect(t.photos.handedOver, [photo], reason: 'Google Photos opens with the photo');
    });

    testWidgets('one failure keeps the rest and can be tried again', (tester) async {
      final server = FakeServer()..pairs = [pairJson(1, 'Crete')];
      final t = await pumpApp(tester, server: server);
      final good = FakePhoto('good.jpg'), bad = FakePhoto('bad.jpg', fails: true);
      final draft = t.state.draft..add([good, bad]);
      expect(draft.pairs, {1}, reason: 'the only pair is chosen by itself');
      expect(await draft.send(), isFalse);
      expect(t.state.prefs.getString('unsent'), contains('bad.jpg'));
      expect(t.state.prefs.getString('unsent'), isNot(contains('good.jpg')));
      good.sentTo = null;
      bad.fails = false;
      expect(await draft.send(), isTrue);
      expect(good.sentTo, isNull, reason: 'not sent twice');
      expect(t.state.prefs.getString('unsent'), isNull);
    });

    testWidgets('photos left over from an earlier run come back', (tester) async {
      final server = FakeServer()..pairs = [pairJson(1, 'Crete')];
      final t = await pumpApp(
        tester,
        server: server,
        saved: {
          'unsent': jsonEncode({
            'photos': [
              {'name': 'left.jpg'},
            ],
            'pairs': [1],
          }),
        },
      );
      expect(t.state.draft.photos.single.photo.name, 'left.jpg');
    });
  });

  testWidgets('an ended session returns to login and forgets the token', (tester) async {
    final t = await pumpApp(tester);
    t.server.signedIn = false;
    await t.state.refresh().catchError((_) {});
    await tester.pumpAndSettle();
    expect(find.byType(AutofillGroup), findsOneWidget);
    expect(t.sessions.token, isNull);
  });

  testWidgets('settings list the license, creator, source, and check for updates', (tester) async {
    final server = FakeServer();
    server.on['GET /updates'] = (_) => FakeServer.json({'stable': null, 'nightly': null});
    await pumpApp(tester, server: server, location: '/settings', phone: false);
    await tester.scrollUntilVisible(find.text('Check latest version'), 200, scrollable: find.byType(Scrollable).first);
    for (final t in ['MIT', 'Nikos Koukis', 'bergercookie/share-gphotos-immich']) {
      expect(find.text(t), findsOneWidget);
    }
    await tester.ensureVisible(find.text('Check latest version'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Check latest version'));
    await tester.pumpAndSettle();
    expect(find.text('This is a development build, so it cannot be compared.'), findsOneWidget);
  });
}
