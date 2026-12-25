import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/app_state.dart';
import '../../data/models.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/crease.dart';
import '../../ui/page.dart';
import '../pairs/pair_screen.dart';
import '../pairs/pairs_screen.dart';
import '../share/photo_tile.dart';

const _filters = ['All', 'On the way', 'Waiting for you', 'Failed'];
const _page = 50;

/// Every photo and how far it got on each side.
class ActivityScreen extends StatefulWidget {
  const ActivityScreen({super.key});

  @override
  State<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends State<ActivityScreen> {
  int _filter = 0, _shown = _page;

  bool _matches(Item i) => switch (_filter) {
    0 => true,
    1 => i.pending,
    2 => i.waiting,
    _ => i.failed,
  };

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final p = context.palette;
    final matching = app.library.items.reversed.where(_matches);
    final items = matching.take(_shown).toList();
    final failed = app.library.items.where((i) => i.failed).toList();
    return PageBody(
      title: 'Activity',
      maxWidth: 820,
      onRefresh: () async => app.engine.wake(),
      trailing: failed.length > 1 ? PlainButton('Retry all failed', onTap: () => app.engine.retryFailed(failed)) : null,
      children: [
        const ConnectionNotes(),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final (value, label) in _filters.indexed)
                Tappable(
                  label: label,
                  selected: _filter == value,
                  onTap: () => setState(() {
                    _filter = value;
                    _shown = _page;
                  }),
                  builder: (context, hovered, _) => Container(
                    padding: const EdgeInsets.fromLTRB(0, Space.m, 0, Space.s),
                    margin: const EdgeInsets.only(right: Space.xl),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: _filter == value ? p.blue : Colors.transparent, width: 3),
                      ),
                    ),
                    child: Text(
                      label,
                      style: context.type.strong.copyWith(color: _filter == value || hovered ? p.ink : p.inkSoft),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: Space.l),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.xl),
            child: Text(switch (_filter) {
              0 => 'Nothing has been shared yet.',
              1 => 'Nothing is on its way.',
              2 => 'Nothing is waiting for you.',
              _ => 'Nothing has failed.',
            }, style: context.type.soft),
          )
        else
          Sheet(
            padding: const EdgeInsets.symmetric(horizontal: Space.l),
            child: Column(
              children: [
                for (final (i, item) in items.indexed) ...[
                  if (i > 0) const Rule(),
                  _ItemRow(item, pair: app.library.pair(item.pairId)),
                ],
              ],
            ),
          ),
        if (matching.length > _shown) ...[
          const SizedBox(height: Space.l),
          Align(
            alignment: Alignment.centerLeft,
            child: PlainButton('Show older', onTap: () => setState(() => _shown += _page)),
          ),
        ],
      ],
    );
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow(this.item, {required this.pair});

  final Item item;
  final Pair? pair;

  static String _sentence(Item i) {
    final a = i.immich.state, g = i.google.state;
    String side(DeliveryState s, String name) => switch (s) {
      DeliveryState.done => 'In $name',
      DeliveryState.pending => 'On its way to $name',
      DeliveryState.failed => 'Not in $name',
      DeliveryState.manual => 'Waiting for you to add it in $name',
      DeliveryState.skipped => 'Left out of $name',
    };
    if (a == DeliveryState.done && g == DeliveryState.done) return 'In both';
    if (a == DeliveryState.pending && g == DeliveryState.pending) return 'On its way to both';
    if (a == DeliveryState.done) return side(g, 'Google Photos');
    if (g == DeliveryState.done) return side(a, 'Immich');
    return '${side(a, 'Immich')}. ${side(g, 'Google Photos')}';
  }

  @override
  Widget build(BuildContext context) {
    final type = context.type;
    final app = AppScope.of(context);
    final reasons = {item.immich.error, item.google.error}..remove('');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PhotoTile(name: item.name, isVideo: item.isVideo, size: 60, image: app.picture(item)),
          const SizedBox(width: Space.l),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.name, style: type.strong, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  '${pair?.immichName ?? 'Removed pair'}, ${ago(item.createdAt)}',
                  style: type.small,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  item.progress > 0 ? '${_sentence(item)}, ${(item.progress * 100).round()}%' : _sentence(item),
                  style: type.small,
                ),
                for (final r in reasons)
                  Padding(
                    padding: const EdgeInsets.only(top: Space.xs),
                    child: Text(r, style: item.failed ? type.small.copyWith(color: context.palette.wax) : type.small),
                  ),
                if (item.failed || item.waiting)
                  Wrap(
                    spacing: Space.xl,
                    children: [
                      if (item.failed) ...[
                        TextLink('Try again', onTap: () => app.engine.retryFailed([item])),
                        TextLink('Give up', onTap: () => app.engine.giveUp(item)),
                      ],
                      if (item.waiting)
                        TextLink('Add in Google Photos', onTap: () => context.go('/pairs/${item.pairId}/hand-over')),
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(width: Space.m),
          Padding(
            padding: const EdgeInsets.only(top: Space.xs),
            child: StateGlyph(immich: item.immich.state, google: item.google.state),
          ),
        ],
      ),
    );
  }
}
