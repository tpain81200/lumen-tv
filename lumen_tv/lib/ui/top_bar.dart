import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../models.dart' show hm;
import 'tv_widgets.dart';

class TopTab {
  final int page;
  final String label;
  final IconData? icon; // icon-only tab (Search, Settings)
  const TopTab(this.page, this.label, {this.icon});
}

/// The app's navigation along the top: Lumen, the page tabs, then the
/// clock, the VPN state and Settings. On a TV, Left/Right move along it, OK
/// opens a page, Down goes back into the page.
class TopBar extends StatefulWidget {
  final List<TopTab> tabs;
  final int current;
  final ValueChanged<int> onPage;
  final VoidCallback onDown;
  final VoidCallback onSettings;
  final VoidCallback onBack;
  final VoidCallback onMenu;
  final FocusNode scope;

  const TopBar({
    super.key,
    required this.tabs,
    required this.current,
    required this.onPage,
    required this.onDown,
    required this.onSettings,
    required this.onBack,
    required this.onMenu,
    required this.scope,
  });

  /// Settings' place in [nodes] (after the tabs).
  static const settingsPage = -1;

  @override
  State<TopBar> createState() => TopBarState();
}

class TopBarState extends State<TopBar> {
  final Map<int, FocusNode> _nodes = {};
  late Timer _clock;
  DateTime _now = DateTime.now();
  bool _backDown = false;

  FocusNode _node(int page) => _nodes.putIfAbsent(page, () => FocusNode(debugLabel: 'tab $page'));

  /// Puts the remote on the current page's tab.
  void focusCurrent() => _node(widget.current).requestFocus();

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  List<int> get _order => [for (final t in widget.tabs) t.page, TopBar.settingsPage];

  KeyEventResult _onKey(int page, KeyEvent e) {
    final k = e.logicalKey;
    if (e is KeyUpEvent && (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack)) {
      // Only if the press started here (not the hold that brought us here).
      if (_backDown) widget.onBack();
      _backDown = false;
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent && (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack)) {
      _backDown = true;
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) {
      if (isOkKey(k)) {
        page == TopBar.settingsPage ? widget.onSettings() : widget.onPage(page);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (isOkKey(k)) return KeyEventResult.handled;
    final order = _order;
    final i = order.indexOf(page);
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
      final j = (i + (k == LogicalKeyboardKey.arrowLeft ? -1 : 1)).clamp(0, order.length - 1);
      _node(order[j]).requestFocus();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      widget.onDown();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp) return KeyEventResult.handled;
    // On the tabs, Back (on release) goes to the show; holding it does nothing.
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack) {
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.contextMenu) {
      widget.onMenu();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final vpn = app.serverStatus['vpn'];
    final vpnOk = vpn is Map && vpn['ok'] == true;
    final text = widget.tabs.where((t) => t.icon == null).toList();
    final icons = widget.tabs.where((t) => t.icon != null).toList();
    return Focus(
      focusNode: widget.scope,
      canRequestFocus: false,
      skipTraversal: true,
      child: SizedBox(
        height: 52,
        child: Row(children: [
          const AppLogo(size: 30),
          const SizedBox(width: 10),
          const Text('Lumen',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
          const SizedBox(width: 28),
          for (final t in text) ...[
            _Tab(
              node: _node(t.page),
              label: t.label,
              current: t.page == widget.current,
              onKey: (e) => _onKey(t.page, e),
              onTap: () => widget.onPage(t.page),
            ),
            const SizedBox(width: 6),
          ],
          for (final t in icons) ...[
            _Tab(
              node: _node(t.page),
              icon: t.icon,
              label: t.label,
              current: t.page == widget.current,
              onKey: (e) => _onKey(t.page, e),
              onTap: () => widget.onPage(t.page),
            ),
            const SizedBox(width: 6),
          ],
          const Spacer(),
          Tooltip(
            message: app.direct
                ? 'Straight to ${app.source?.label ?? 'the provider'}'
                : vpnOk
                    ? 'Mullvad · ${vpn['exit'] ?? ''}'
                    : 'VPN down: streams blocked',
            child: Icon(
              app.direct
                  ? Icons.link_rounded
                  : (vpnOk ? Icons.shield_outlined : Icons.gpp_maybe_outlined),
              size: 20,
              color: app.direct ? Ui.faint : (vpnOk ? Ui.ok : Ui.live),
            ),
          ),
          const SizedBox(width: 16),
          Text(hm(_now), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(width: 14),
          _Tab(
            node: _node(TopBar.settingsPage),
            icon: Icons.settings_outlined,
            label: 'Settings',
            current: false,
            onKey: (e) => _onKey(TopBar.settingsPage, e),
            onTap: widget.onSettings,
          ),
        ]),
      ),
    );
  }
}

class _Tab extends StatefulWidget {
  final FocusNode node;
  final String label;
  final IconData? icon;
  final bool current;
  final KeyEventResult Function(KeyEvent) onKey;
  final VoidCallback onTap;

  const _Tab({
    required this.node,
    required this.label,
    this.icon,
    required this.current,
    required this.onKey,
    required this.onTap,
  });

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final lit = _focused || _hovered;
    final bg = lit ? Ui.text : (widget.current ? const Color(0x1FFFFFFF) : Colors.transparent);
    final fg = lit ? Ui.bg : (widget.current ? Ui.text : Ui.dim);
    final child = widget.icon != null
        ? Icon(widget.icon, size: 22, color: fg)
        : Text(widget.label,
            style: TextStyle(
                fontSize: 16,
                fontWeight: widget.current || lit ? FontWeight.w700 : FontWeight.w500,
                color: fg));
    return Focus(
      focusNode: widget.node,
      skipTraversal: true, // the bar moves itself; pages' arrows never land here
      onKeyEvent: (_, e) => widget.onKey(e),
      onFocusChange: (f) => setState(() => _focused = f),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Tooltip(
            message: widget.icon != null ? widget.label : '',
            child: AnimatedScale(
              scale: _focused ? 1.06 : 1,
              duration: Ui.fast,
              curve: Ui.ease,
              child: AnimatedContainer(
                duration: Ui.fast,
                curve: Ui.ease,
                padding: widget.icon != null
                    ? const EdgeInsets.all(9)
                    : const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: _focused
                      ? const [BoxShadow(color: Color(0x33FFFFFF), blurRadius: 16)]
                      : const [],
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
