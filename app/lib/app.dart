import 'dart:async';

import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'data/app_state.dart';
import 'data/failure.dart';
import 'features/activity/activity_screen.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/pairs/hand_over_screen.dart';
import 'features/pairs/new_pair_screen.dart';
import 'features/pairs/pair_screen.dart';
import 'features/pairs/pairs_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/share/share_screen.dart';
import 'platform/phone.dart';
import 'theme/theme.dart';
import 'ui/shell.dart';

class MainApp extends StatefulWidget {
  const MainApp({super.key, required this.state, this.initialLocation});

  final AppState state;
  final String? initialLocation;

  @override
  State<MainApp> createState() => _MainAppState();
}

class _MainAppState extends State<MainApp> {
  late final AppState _app = widget.state;
  late final GoRouter _router = _buildRouter();
  late final StreamSubscription<List<LocalPhoto>> _incoming;
  String? _wanted;

  @override
  void initState() {
    super.initState();
    _incoming = _app.phone.incoming.listen(
      (photos) {
        _app.draft.add(photos);
        _open('/share');
      },
      onError: (Object e) {
        _app.setProblem(e is Failure ? e.message : 'The shared photos could not be read');
        _open('/share');
      },
    );
  }

  /// Opens a page now, or once the app is ready for it.
  void _open(String path) {
    _wanted = path;
    _router.go(path);
  }

  @override
  void dispose() {
    _incoming.cancel();
    _router.dispose();
    super.dispose();
  }

  String? _redirect(BuildContext context, GoRouterState state) {
    final path = state.matchedLocation;
    if (!_app.started) {
      if (path == '/starting') return null;
      if (path != '/') _wanted = state.uri.toString();
      return '/starting';
    }
    if (_app.immich == null) return path == '/welcome' ? null : '/welcome';
    if (path == '/' || path == '/starting') return _wanted ?? '/pairs';
    if (path != '/welcome') _wanted = null;
    return null;
  }

  GoRouter _buildRouter() {
    GoRoute page(String path, Widget Function(GoRouterState s) build, [List<RouteBase> routes = const []]) =>
        GoRoute(path: path, pageBuilder: (context, s) => _page(context, s, build(s)), routes: routes);
    int id(GoRouterState s) => int.tryParse(s.pathParameters['id']!) ?? 0;
    return GoRouter(
      initialLocation: widget.initialLocation,
      refreshListenable: _app,
      redirect: _redirect,
      errorPageBuilder: (context, s) => _page(context, s, const NotFoundScreen()),
      routes: [
        page('/', (_) => const StartingScreen()),
        page('/starting', (_) => const StartingScreen()),
        page('/welcome', (_) => const OnboardingScreen()),
        ShellRoute(
          pageBuilder: (context, s, child) => NoTransitionPage(
            key: s.pageKey,
            child: Shell(location: s.uri.path, child: child),
          ),
          routes: [
            page('/pairs', (_) => const PairsScreen(), [
              page('new', (_) => const NewPairScreen()),
              page(':id', (s) => PairScreen(id: id(s)), [
                page('hand-over', (s) => HandOverScreen(id: id(s), openNow: s.uri.queryParameters['now'] == '1')),
              ]),
            ]),
            page('/share', (_) => const ShareScreen()),
            page('/activity', (_) => const ActivityScreen()),
            page('/settings', (_) => const SettingsScreen()),
          ],
        ),
      ],
    );
  }

  /// Pages fade and slide a little, instead of the platform's transition.
  Page<void> _page(BuildContext context, GoRouterState s, Widget child) => CustomTransitionPage(
    key: s.pageKey,
    transitionDuration: Motion.page(context),
    reverseTransitionDuration: Motion.quick(context),
    child: ColoredBox(color: context.palette.board, child: child),
    transitionsBuilder: (context, animation, _, child) {
      final t = CurvedAnimation(parent: animation, curve: Motion.curve);
      return FadeTransition(
        opacity: t,
        child: AnimatedBuilder(
          animation: t,
          builder: (_, child) => Transform.translate(offset: Offset(0, Space.m * (1 - t.value)), child: child),
          child: child,
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => AppScope(
    state: _app,
    child: ListenableBuilder(
      listenable: _app,
      builder: (context, _) => MaterialApp.router(
        title: 'share-gphotos-immich',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Palette.light),
        darkTheme: buildTheme(Palette.dark),
        themeMode: _app.themeMode,
        themeAnimationDuration: Duration.zero,
        routerConfig: _router,
        builder: (context, child) {
          final p = context.palette;
          final light = p.brightness == Brightness.light;
          return AnnotatedRegion(
            value: SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: light ? Brightness.dark : Brightness.light,
              systemNavigationBarColor: p.rail,
              systemNavigationBarIconBrightness: Brightness.light,
            ),
            child: Material(
              color: p.board,
              child: DefaultTextStyle(style: context.type.body, child: child!),
            ),
          );
        },
      ),
    ),
  );
}
