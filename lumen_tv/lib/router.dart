import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'app_state.dart';
import 'ui/guide_screen.dart';
import 'ui/home_screen.dart';
import 'ui/login_screen.dart';
import 'ui/player_screen.dart';
import 'ui/search_screen.dart';
import 'ui/shell.dart';

/// Page addresses: / (guide), /channels, /search, /watch (full-screen player),
/// and /login. Back/forward and reload work like any
/// website; switching pages has no animation.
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
        StatefulShellRoute(
          builder: (context, state, shell) => shell,
          navigatorContainerBuilder: (context, shell, children) =>
              AppShell(shell: shell, children: children),
          branches: [
            StatefulShellBranch(routes: [
              GoRoute(
                  path: '/', pageBuilder: (c, s) => const NoTransitionPage(child: GuideScreen())),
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
          ],
        ),
      ],
    );
