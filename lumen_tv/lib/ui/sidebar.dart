import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import 'tv_widgets.dart';

/// Shows whether the server's traffic is leaving through Mullvad (or, when
/// signed in straight to a provider, which one).
class VpnBadge extends StatelessWidget {
  final bool open;

  /// Fades the text with the sidebar's labels (null: always shown).
  final Animation<double>? labels;
  const VpnBadge({super.key, this.open = true, this.labels});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final vpn = app.serverStatus['vpn'];
    final ok = vpn is Map && vpn['ok'] == true;
    final label = app.direct
        ? 'Direct to ${app.source?.label ?? 'provider'}'
        : vpn is! Map
            ? 'VPN: checking'
            : ok
                ? 'Mullvad · ${vpn['exit'] ?? ''}'
                : 'VPN down: streams blocked';
    return Tooltip(
      message: label,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 4, 8, 12),
        child: Row(children: [
          app.direct
              ? const Icon(Icons.link, size: 20, color: muted)
              : Icon(ok ? Icons.shield : Icons.shield_outlined,
                  size: 20, color: ok ? const Color(0xFF3FB950) : Colors.redAccent),
          if (open) ...[
            const SizedBox(width: 14),
            Expanded(
              child: FadeTransition(
                opacity: labels ?? const AlwaysStoppedAnimation(1),
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, color: muted)),
              ),
            ),
          ],
        ]),
      ),
    );
  }
}

/// Phone-width navigation: a bottom bar.
class CompactNav extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onPage;
  final VoidCallback onMore;
  final bool vod;

  const CompactNav({
    super.key,
    required this.currentIndex,
    required this.onPage,
    required this.onMore,
    this.vod = true,
  });

  @override
  Widget build(BuildContext context) {
    // (page index, icon, label); -1 = More. Page numbers: see shell.dart.
    final dest = <(int, IconData, String)>[
      (0, Icons.home_rounded, 'Home'),
      (1, Icons.view_timeline_rounded, 'Guide'),
      (2, Icons.view_list_rounded, 'Live'),
      if (vod) (4, Icons.movie_rounded, 'Movies'),
      if (vod) (5, Icons.video_library_rounded, 'Series'),
      if (!vod) (3, Icons.search_rounded, 'Search'),
      (-1, Icons.more_horiz_rounded, 'More'),
    ];
    final selected = dest.indexWhere((d) => d.$1 == currentIndex);
    return NavigationBar(
      height: 66,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      selectedIndex: selected < 0 ? dest.length - 1 : selected,
      onDestinationSelected: (i) => dest[i].$1 < 0 ? onMore() : onPage(dest[i].$1),
      destinations: [
        for (final d in dest) NavigationDestination(icon: Icon(d.$2), label: d.$3),
      ],
    );
  }
}
