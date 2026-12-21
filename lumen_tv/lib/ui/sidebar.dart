import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import 'tv_widgets.dart';

class SidebarItem {
  final IconData icon;
  final String label;
  final VoidCallback onSelect;
  final bool active;
  final FocusNode? focusNode;

  const SidebarItem(this.icon, this.label, this.onSelect, {this.active = false, this.focusNode});
}

/// Collapsible left menu: a slim icon rail that expands with labels while it
/// has focus or the mouse is over it. Right/Back/Menu returns focus to
/// wherever it was before. It belongs to the app shell, so it is built once
/// and stays put while the pages beside it change.
class AppSidebar extends StatefulWidget {
  static const railW = 64.0;
  static const menuW = 270.0;

  final List<SidebarItem> items;
  final List<SidebarItem> bottomItems;
  final Widget Function(Animation<double> labels)? status;
  final ValueNotifier<bool> open;

  const AppSidebar({
    super.key,
    required this.items,
    required this.open,
    this.bottomItems = const [],
    this.status,
  });

  @override
  State<AppSidebar> createState() => _AppSidebarState();
}

class _AppSidebarState extends State<AppSidebar> with SingleTickerProviderStateMixin {
  final _scope = FocusNode(debugLabel: 'sidebar', canRequestFocus: false, skipTraversal: true);
  FocusNode? _lastOutside;

  // 0 = slim rail, 1 = open menu. The menu is laid out once at full width and
  // only the visible width animates, so nothing re-flows while it moves.
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    reverseDuration: const Duration(milliseconds: 160),
  );
  late final Animation<double> _reveal =
      CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
  late final Animation<double> _labels =
      CurvedAnimation(parent: _anim, curve: const Interval(0.35, 1, curve: Curves.easeOut));

  bool _hover = false;
  Timer? _hoverTimer;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_trackFocus);
    widget.open.addListener(_sync);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_trackFocus);
    widget.open.removeListener(_sync);
    _hoverTimer?.cancel();
    _anim.dispose();
    _scope.dispose();
    super.dispose();
  }

  void _sync() {
    if (widget.open.value || _hover) {
      _anim.forward();
    } else {
      _anim.reverse();
    }
  }

  /// A short pause before opening on hover, so sweeping the mouse past the
  /// rail doesn't flick the menu open and shut.
  void _setHover(bool on) {
    _hoverTimer?.cancel();
    _hoverTimer = Timer(Duration(milliseconds: on ? 120 : 180), () {
      _hover = on;
      _sync();
    });
  }

  void _trackFocus() {
    final f = FocusManager.instance.primaryFocus;
    if (f != null && !_scope.hasFocus && f.context != null) _lastOutside = f;
  }

  void _close() {
    final last = _lastOutside;
    if (last != null && last.context != null && last.canRequestFocus) {
      last.requestFocus();
    } else {
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.escape ||
        k == LogicalKeyboardKey.backspace ||
        k == LogicalKeyboardKey.contextMenu) {
      if (e is KeyDownEvent) _close();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft) return KeyEventResult.handled;
    return KeyEventResult.ignored;
  }

  Widget _label(String text, {Color? color}) => FadeTransition(
        opacity: _labels,
        child: Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: color)),
      );

  /// The menu is laid out at full width and the closed rail shows only its
  /// left edge; each item's highlight is cut to the visible width (with
  /// rounded corners) so it never looks sliced off at the rail's edge.
  Widget _item(SidebarItem it) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Align(
          alignment: Alignment.centerLeft,
          child: AnimatedBuilder(
            animation: _reveal,
            builder: (context, child) => SizedBox(
              height: 48, // 24 px icon + 12 px padding above and below
              width: (AppSidebar.railW - 12) +
                  (AppSidebar.menuW - AppSidebar.railW) * _reveal.value,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: OverflowBox(
                  alignment: Alignment.centerLeft,
                  minWidth: AppSidebar.menuW - 12,
                  maxWidth: AppSidebar.menuW - 12,
                  child: child,
                ),
              ),
            ),
            child: _tile(it),
          ),
        ),
      );

  Widget _tile(SidebarItem it) => FocusTile(
          focusNode: it.focusNode,
          selected: it.active,
          onSelect: () {
            _close();
            it.onSelect();
          },
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            Icon(it.icon, size: 24, color: it.active ? accent : null),
            const SizedBox(width: 14),
            Expanded(child: _label(it.label, color: it.active ? accent : null)),
          ]),
        );

  /// The full-width menu. Built once per state change, not per frame.
  Widget _menu() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
        child: CustomScrollView(slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 0, 16),
              child: Row(children: [
                const AppLogo(size: 30),
                const SizedBox(width: 10),
                FadeTransition(
                  opacity: _labels,
                  child: const Text('Lumen TV',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                ),
              ]),
            ),
          ),
          SliverList.list(children: [for (final it in widget.items) _item(it)]),
          // Pushes the status and Exit/Sign out to the bottom; scrolls when short.
          SliverFillRemaining(
            hasScrollBody: false,
            child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
              if (widget.status != null) widget.status!(_labels),
              for (final it in widget.bottomItems) _item(it),
            ]),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final menu = _menu();
    return RepaintBoundary(
      child: MouseRegion(
        onEnter: (_) => _setHover(true),
        onExit: (_) => _setHover(false),
        child: Focus(
          focusNode: _scope,
          onFocusChange: (f) => widget.open.value = f,
          onKeyEvent: _onKey,
          child: FocusTraversalGroup(
            child: AnimatedBuilder(
              animation: _reveal,
              child: menu,
              builder: (context, child) {
                final t = _reveal.value;
                return Container(
                  width: AppSidebar.railW + (AppSidebar.menuW - AppSidebar.railW) * t,
                  decoration: BoxDecoration(
                    color: Color.lerp(surface, const Color(0xF2161B22), t),
                    borderRadius: BorderRadius.circular(14),
                    boxShadow: t == 0
                        ? const []
                        : [BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.6 * t), blurRadius: 24)],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: OverflowBox(
                      alignment: Alignment.centerLeft,
                      minWidth: AppSidebar.menuW,
                      maxWidth: AppSidebar.menuW,
                      child: child,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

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

/// Phone-width navigation: a bottom bar instead of the sidebar.
/// Destinations: 0 Guide, 1 Channels, 2 Search, then Groups and More.
class CompactNav extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onPage;
  final VoidCallback onGroups;
  final VoidCallback onMore;

  const CompactNav({
    super.key,
    required this.currentIndex,
    required this.onPage,
    required this.onGroups,
    required this.onMore,
  });

  @override
  Widget build(BuildContext context) {
    return NavigationBar(
      height: 64,
      backgroundColor: surface,
      indicatorColor: const Color(0x552EC4B6),
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      selectedIndex: currentIndex,
      onDestinationSelected: (i) => switch (i) {
        3 => onGroups(),
        4 => onMore(),
        _ => onPage(i),
      },
      destinations: const [
        NavigationDestination(icon: Icon(Icons.view_timeline), label: 'Guide'),
        NavigationDestination(icon: Icon(Icons.list), label: 'Channels'),
        NavigationDestination(icon: Icon(Icons.search), label: 'Search'),
        NavigationDestination(icon: Icon(Icons.filter_list), label: 'Groups'),
        NavigationDestination(icon: Icon(Icons.more_horiz), label: 'More'),
      ],
    );
  }
}
