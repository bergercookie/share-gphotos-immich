import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twofold/theme/theme.dart';
import 'package:twofold/ui/icons.dart';
import 'package:material_ui/material_ui.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

void main() {
  for (final p in [Palette.light, Palette.dark]) {
    group(p.brightness.name, () {
      final text = {
        'ink on board': (p.ink, p.board),
        'ink on sheet': (p.ink, p.sheet),
        'soft ink on board': (p.inkSoft, p.board),
        'soft ink on sheet': (p.inkSoft, p.sheet),
        'link on board': (p.blue, p.board),
        'link on sheet': (p.blue, p.sheet),
        'button': (p.onBlue, p.blue),
        'button, right half': (p.onBlue, Color.lerp(p.blue, p.sheet, 0.13)!),
        'button, hovered': (p.onBlue, Color.lerp(p.blueLit, p.sheet, 0.13)!),
        'navigation': (p.onRail, p.rail),
        'navigation, other': (p.onRailSoft, p.rail),
        'navigation, active': (p.onRail, p.railActive),
        'problem on board': (p.wax, p.board),
        'problem on sheet': (p.wax, p.sheet),
        'ink on problem': (p.ink, p.waxWash),
        'waiting': (p.onTape, p.tape),
      };
      text.forEach((name, pair) {
        test('$name is readable', () => expect(contrast(pair.$1, pair.$2), greaterThanOrEqualTo(4.5)));
      });
      test('field borders are visible', () => expect(contrast(p.inkSoft, p.sheet), greaterThanOrEqualTo(3)));
    });
  }

  test('only the theme sets colours, sizes, fonts and corners', () {
    final literal = RegExp(
      r'Color\(0x|Color\.from|Colors\.(?!transparent)|fontSize:\s*[\d.]|fontFamily|Radius\.(circular|elliptical)|fromSeed',
    );
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && !f.path.startsWith('lib/theme/'))
          for (final (i, line) in f.readAsLinesSync().indexed)
            if (literal.hasMatch(line)) '${f.path}:${i + 1} ${line.trim()}',
    ];
    // The status bar sits above the app's own surfaces and has no colour.
    expect(found, isEmpty);
  });

  testWidgets('every icon can be drawn', (tester) async {
    await tester.pumpWidget(
      Theme(
        data: buildTheme(Palette.light),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Wrap(children: [for (final g in Glyph.values) GlyphIcon(g)]),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(GlyphIcon), findsNWidgets(Glyph.values.length));
  });
}
