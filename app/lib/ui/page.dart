import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import 'controls.dart';
import 'crease.dart';
import 'icons.dart';

/// The frame of every screen: a large title that scrolls with the content.
class PageBody extends StatelessWidget {
  const PageBody({
    super.key,
    required this.title,
    required this.children,
    this.intro,
    this.trailing,
    this.back,
    this.maxWidth = Shape.wide,
    this.onRefresh,
  });

  final String title;
  final String? intro;
  final Widget? trailing;
  final VoidCallback? back;
  final List<Widget> children;
  final double maxWidth;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= Shape.sideNavigation;
    final side = wide ? Space.huge : Space.l + 4;
    final list = ListView(
      padding: EdgeInsets.fromLTRB(side, wide ? Space.huge : Space.xl, side, Space.huge),
      children: [
        Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (back != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Transform.translate(
                      offset: const Offset(-Space.m, -Space.s),
                      child: IconAction(Glyph.back, label: 'Back', onTap: back),
                    ),
                  ),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: Space.l,
                  runSpacing: Space.m,
                  children: [
                    Semantics(header: true, child: Text(title, style: wide ? context.type.poster : context.type.title)),
                    ?trailing,
                  ],
                ),
                if (intro != null) ...[
                  const SizedBox(height: Space.s),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: Shape.reading),
                    child: Text(intro!, style: context.type.soft),
                  ),
                ],
                const SizedBox(height: Space.xl),
                ...children,
              ],
            ),
          ),
        ),
      ],
    );
    return SafeArea(
      bottom: false,
      child: onRefresh == null
          ? list
          : RefreshIndicator(
              onRefresh: onRefresh!,
              color: context.palette.onBlue,
              backgroundColor: context.palette.blue,
              child: list,
            ),
    );
  }
}

/// A flat surface for grouped content.
class Sheet extends StatelessWidget {
  const Sheet({super.key, required this.child, this.padding = const EdgeInsets.all(Space.xl - 4)});

  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(color: context.palette.sheet, borderRadius: Shape.corner),
    child: child,
  );
}

class Rule extends StatelessWidget {
  const Rule({super.key});

  @override
  Widget build(BuildContext context) => Container(height: 1, color: context.palette.rule);
}

enum NoteKind { info, error, waiting }

/// A message that stays on the page until its cause is gone.
class Note extends StatelessWidget {
  const Note(this.text, {super.key, this.kind = NoteKind.info, this.action, this.onAction});

  final String text;
  final NoteKind kind;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final (edge, fill, ink) = switch (kind) {
      NoteKind.info => (p.blue, p.sheet, p.ink),
      NoteKind.error => (p.wax, p.waxWash, p.ink),
      NoteKind.waiting => (p.tape, p.tape, p.onTape),
    };
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: Space.l, vertical: Space.m),
        decoration: BoxDecoration(
          color: fill,
          border: Border(left: BorderSide(color: edge, width: 5)),
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Space.l,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.xs),
              child: Text(text, style: context.type.body.copyWith(color: ink)),
            ),
            if (action != null)
              Tappable(
                label: action,
                onTap: onAction,
                builder: (context, _, _) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.m),
                  child: Underlined(action!, color: ink),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Fills a screen that has nothing to show yet.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.title, required this.text, this.action});

  final String title, text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CustomPaint(
            size: const Size(148, 96),
            painter: CreasePainter(left: p.blue, right: p.sheet, depth: 13, outline: p.ink),
          ),
          const SizedBox(height: Space.xl),
          Text(title, style: context.type.heading),
          const SizedBox(height: Space.s),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Text(text, style: context.type.soft),
          ),
          if (action != null) ...[const SizedBox(height: Space.xl), action!],
        ],
      ),
    );
  }
}

/// Shows a future's three states the same way everywhere.
class Loaded<T> extends StatelessWidget {
  const Loaded({super.key, required this.snapshot, required this.builder, required this.onRetry});

  final AsyncSnapshot<T> snapshot;
  final Widget Function(T value) builder;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    if (snapshot.hasError && snapshot.connectionState == ConnectionState.done) {
      return Note('${snapshot.error}', kind: NoteKind.error, action: 'Try again', onAction: onRetry);
    }
    if (snapshot.data case final value?) return builder(value);
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: Space.xl),
      child: Align(alignment: Alignment.centerLeft, child: Working(size: 34)),
    );
  }
}

/// Asks before something that cannot be undone.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String text,
  required String action,
}) async {
  final yes = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Cancel',
    barrierColor: Palette.cyanDark.withValues(alpha: 0.6),
    transitionDuration: Motion.page(context),
    transitionBuilder: (_, animation, _, child) => FadeTransition(opacity: animation, child: child),
    pageBuilder: (context, _, _) => Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Material(
            type: MaterialType.transparency,
            child: Sheet(
              padding: const EdgeInsets.all(Space.xl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: context.type.heading),
                  const SizedBox(height: Space.s),
                  Text(text, style: context.type.body),
                  const SizedBox(height: Space.xl),
                  Wrap(
                    spacing: Space.m,
                    runSpacing: Space.m,
                    children: [
                      PlainButton(action, danger: true, onTap: () => Navigator.of(context).pop(true)),
                      PlainButton('Cancel', onTap: () => Navigator.of(context).pop(false)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return yes ?? false;
}
