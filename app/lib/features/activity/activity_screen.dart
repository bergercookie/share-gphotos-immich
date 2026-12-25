import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/api.dart';
import '../../data/app_state.dart';
import '../../data/models.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/crease.dart';
import '../../ui/page.dart';
import '../pairs/pair_screen.dart';
import '../pairs/pairs_screen.dart';
import '../share/photo_tile.dart';

const _filters = [('', 'All'), ('pending', 'On the way'), ('manual', 'Waiting for you'), ('failed', 'Failed')];

/// Every photo and how far it got on each side.
class ActivityScreen extends StatefulWidget {
  const ActivityScreen({super.key});

  @override
  State<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends State<ActivityScreen> {
  String _filter = '';
  List<Item>? _items;
  bool _more = false, _loading = false;
  String _error = '';
  AppState? _app;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The app state changes whenever the server is polled, so this keeps the
    // newest page current without a timer of its own.
    _app = AppScope.of(context);
    unawaited(_load());
  }

  Future<void> _load({bool older = false}) async {
    if (_loading || _app?.phase != Phase.signedIn) return;
    _loading = true;
    final filter = _filter;
    try {
      final current = _items ?? const <Item>[];
      final page = await _app!.api.items(before: older ? current.last.id : null, state: filter);
      if (!mounted || filter != _filter) return;
      setState(() {
        _error = '';
        if (older) {
          _items = [...current, ...page];
          _more = page.length == 50;
        } else {
          final oldest = page.isEmpty ? 0 : page.last.id;
          final tail = page.length < 50 ? const <Item>[] : current.where((i) => i.id < oldest).toList();
          _items = [...page, ...tail];
          if (tail.isEmpty) _more = page.length == 50;
        }
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      _loading = false;
      if (mounted && filter != _filter) unawaited(_load());
    }
  }

  Future<void> _act(String path) async {
    try {
      await _app!.api.call('POST', path);
      await _app!.refresh();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final p = context.palette;
    final items = _items;
    return PageBody(
      title: 'Activity',
      maxWidth: 820,
      onRefresh: app.refresh,
      trailing: app.status.failed > 1 ? PlainButton('Retry all failed', onTap: () => _act('/items/retry')) : null,
      children: [
        const ConnectionNotes(),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final (value, label) in _filters)
                Tappable(
                  label: label,
                  selected: _filter == value,
                  onTap: () {
                    setState(() {
                      _filter = value;
                      _items = null;
                      _more = false;
                    });
                    unawaited(_load());
                  },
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
        if (_error.isNotEmpty) Note(_error, kind: NoteKind.error, action: 'Try again', onAction: _load),
        if (items == null && _error.isEmpty)
          const Align(alignment: Alignment.centerLeft, child: Working(size: 34))
        else if (items != null && items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.xl),
            child: Text(switch (_filter) {
              '' => 'Nothing has been shared yet.',
              'pending' => 'Nothing is on its way.',
              'manual' => 'Nothing is waiting for you.',
              _ => 'Nothing has failed.',
            }, style: context.type.soft),
          )
        else if (items != null)
          Sheet(
            padding: const EdgeInsets.symmetric(horizontal: Space.l),
            child: Column(
              children: [
                for (final (i, item) in items.indexed) ...[
                  if (i > 0) const Rule(),
                  _ItemRow(item, pair: app.status.pair(item.pairId), act: _act),
                ],
              ],
            ),
          ),
        if (_more) ...[
          const SizedBox(height: Space.l),
          Align(
            alignment: Alignment.centerLeft,
            child: PlainButton('Show older', onTap: () => _load(older: true)),
          ),
        ],
      ],
    );
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow(this.item, {required this.pair, required this.act});

  final Item item;
  final Pair? pair;
  final Future<void> Function(String path) act;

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
    final failed = item.immich.state == DeliveryState.failed || item.google.state == DeliveryState.failed;
    final reasons = {item.immich.error, item.google.error}..remove('');
    final waiting = item.google.state == DeliveryState.manual;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PhotoTile(
            name: item.name,
            isVideo: item.isVideo,
            size: 60,
            image: item.hasThumb ? app.picture('/items/${item.id}/thumbnail') : null,
          ),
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
                Text(_sentence(item), style: type.small),
                for (final r in reasons)
                  Padding(
                    padding: const EdgeInsets.only(top: Space.xs),
                    child: Text(r, style: failed ? type.small.copyWith(color: context.palette.wax) : type.small),
                  ),
                if (failed || waiting)
                  Wrap(
                    spacing: Space.xl,
                    children: [
                      if (failed) ...[
                        TextLink('Try again', onTap: () => act('/items/${item.id}/retry')),
                        TextLink('Give up', onTap: () => act('/items/${item.id}/dismiss')),
                      ],
                      if (waiting)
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
