import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'app_state.dart';
import 'ui/guide_screen.dart';
import 'ui/home_hub.dart';
import 'ui/home_screen.dart';
import 'my_tv.dart' show unpackTitle;
import 'ui/live_show.dart';
import 'ui/login_screen.dart';
import 'ui/player_screen.dart';
import 'ui/search_screen.dart';
import 'ui/shell.dart';
import 'ui/shows_screen.dart';
import 'ui/vod_browse_screen.dart';
import 'ui/vod_details_screen.dart';
import 'ui/vod_player_screen.dart';
import 'vod/vod_data.dart';

/// Page addresses: / (home), /guide, /channels, /search, /movies, /series, /shows,
/// /watch (full-screen live player), /movie/<id> and /show/<id> (a title's
/// page), /browse/<kind>/<group> (a whole group), /play (movie player), and
/// /tv/<name> (a show that's only on live TV), /login. Back/forward and reload work like any website.
GoRouter buildRouter(AppState app) => GoRouter(
      initialLocation: '/',
      refreshListenable: app.routeState,
      redirect: (context, state) {
        final at = state.matchedLocation;
        final signedIn = app.signedIn == true;
        if (!signedIn) return at == '/login' ? null : '/login';
        if (at == '/login') return '/';
        return null;
      },
      routes: [
        GoRoute(
          path: '/login',
          pageBuilder: (c, s) => const NoTransitionPage(child: LoginScreen()),
        ),
        GoRoute(
          path: '/watch',
          pageBuilder: (c, s) => CustomTransitionPage(
            child: const PlayerScreen(),
            transitionDuration: const Duration(milliseconds: 150),
            reverseTransitionDuration: const Duration(milliseconds: 120),
            transitionsBuilder: (c, a, _, child) => FadeTransition(opacity: a, child: child),
          ),
        ),
        GoRoute(
          path: '/movie/:id',
          pageBuilder: (c, s) => _fade(VodDetailsScreen(
              key: ValueKey('m${s.pathParameters['id']}'),
              title: _title(s.extra, VodKind.movie, s.pathParameters['id']!))),
        ),
        GoRoute(
          path: '/show/:id',
          pageBuilder: (c, s) => _fade(VodDetailsScreen(
              key: ValueKey('s${s.pathParameters['id']}'),
              title: _title(s.extra, VodKind.series, s.pathParameters['id']!))),
        ),
        GoRoute(
          path: '/tv/:name',
          pageBuilder: (c, s) =>
              _fade(LiveShowScreen(title: unpackTitle(s.pathParameters['name']!) ?? '')),
        ),
        GoRoute(
          path: '/browse/:kind/:group',
          pageBuilder: (c, s) {
            final kind = s.pathParameters['kind'] == 'series' ? VodKind.series : VodKind.movie;
            final g = s.pathParameters['group']!;
            return _fade(VodGroupScreen(
              kind: kind,
              group: g == 'all' ? null : g,
              name: s.extra is String
                  ? s.extra as String
                  : (kind == VodKind.movie ? 'Movies' : 'Series'),
            ));
          },
        ),
        GoRoute(
          path: '/play',
          redirect: (c, s) => s.extra is VodPlayRequest ? null : '/movies',
          pageBuilder: (c, s) => _fade(VodPlayerScreen(request: s.extra as VodPlayRequest)),
        ),
        StatefulShellRoute(
          builder: (context, state, shell) => shell,
          navigatorContainerBuilder: (context, shell, children) =>
              AppShell(shell: shell, children: children),
          branches: [
            StatefulShellBranch(routes: [
              GoRoute(path: '/', pageBuilder: (c, s) => const NoTransitionPage(child: HomeHub())),
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/guide',
                  pageBuilder: (c, s) => const NoTransitionPage(child: GuideScreen())),
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/channels',
                  pageBuilder: (c, s) => const NoTransitionPage(child: HomeScreen())),
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/search',
                  pageBuilder: (c, s) => const NoTransitionPage(child: SearchScreen())),
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/movies',
                  pageBuilder: (c, s) =>
                      const NoTransitionPage(child: VodBrowseScreen(kind: VodKind.movie))),
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/series',
                  pageBuilder: (c, s) =>
                      const NoTransitionPage(child: VodBrowseScreen(kind: VodKind.series))),
            ]),
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/shows',
                  pageBuilder: (c, s) => const NoTransitionPage(child: ShowsScreen())),
            ]),
          ],
        ),
      ],
    );

Page<void> _fade(Widget child) => CustomTransitionPage(
      child: child,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 160),
      transitionsBuilder: (c, a, _, child) => FadeTransition(
        opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
        child: child,
      ),
    );

/// The title passed along when opening a page, or a bare one after a reload.
VodTitle _title(Object? extra, VodKind kind, String id) =>
    extra is VodTitle ? extra : VodTitle(kind: kind, id: id, title: '');
