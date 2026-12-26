import 'dart:async';
import 'dart:io' show Platform, exit;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import 'group_picker.dart';
import 'programme_sheet.dart';
import 'service_picker.dart';
import 'sidebar.dart';
import 'tmdb_key.dart';
import 'top_bar.dart';
import 'tv_widgets.dart';

/// Page indexes in the shell (also the order of the routes in router.dart).
const homePage = 0, guidePage = 1, channelsPage = 2, searchPage = 3, moviesPage = 4, seriesPage = 5;
const showsPage = 6;

/// What the pages need from the shell around them.
class ShellScope extends InheritedWidget {
  /// Puts the remote on the tabs along the top.
  final VoidCallback openMenu;
  final ValueChanged<int> goPage;
  final Future<void> Function() pickGroup;

  /// The remote's Back button (see _AppShellState._onBack).
  final VoidCallback back;

  /// Whether the remote is on the tabs (not in the page).
  final bool Function() tabsFocused;

  const ShellScope({
    super.key,
    required this.back,
    required this.openMenu,
    required this.goPage,
    required this.pickGroup,
    required this.tabsFocused,
    required super.child,
  });

  static ShellScope? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ShellScope>();

  @override
  bool updateShouldNotify(ShellScope old) => false;
}

/// The app frame: tabs along the top (the phone's bottom bar instead), and
/// the pages beneath, side by side so switching is instant and each keeps its
/// place. Only the visible page has tickers running, so its video plays.
///
/// Remote: holding Back, ≡ (Menu), or Up from the top of a page goes to the
/// tabs; Left/Right move along them, OK opens one, Down (or ≡ again) returns to the
/// page where you were. Back returns to what's playing, full screen.
class AppShell extends StatefulWidget {
  final StatefulNavigationShell shell;
  final List<Widget> children;

  const AppShell({super.key, required this.shell, required this.children});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final _bar = FocusNode(debugLabel: 'top-bar', canRequestFocus: false, skipTraversal: true);
  final _pages = FocusNode(debugLabel: 'pages', canRequestFocus: false, skipTraversal: true);
  final _barKey = GlobalKey<TopBarState>();
  final Map<int, FocusNode> _lastInPage = {};

  int get _index => widget.shell.currentIndex;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_track);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_track);
    _backHold?.cancel();
    _bar.dispose();
    _pages.dispose();
    super.dispose();
  }

  /// Remembers where the remote was in each page, for Down from the tabs.
  void _track() {
    final f = FocusManager.instance.primaryFocus;
    if (f != null && _pages.hasFocus && !_bar.hasFocus) _lastInPage[_index] = f;
  }

  bool _tabsFocused() => _bar.hasFocus;

  void _focusTabs() => _barKey.currentState?.focusCurrent();

  /// Into the page: where the remote last was, or its first item.
  void _enterPage() {
    final last = _lastInPage[_index];
    if (last != null && last.context != null && last.canRequestFocus) {
      last.requestFocus();
      return;
    }
    _pages.traversalDescendants
        .where((n) => n.canRequestFocus && n.context != null)
        .firstOrNull
        ?.requestFocus();
  }

  void _goPage(int i) {
    final same = i == _index;
    widget.shell.goBranch(i, initialLocation: same);
    // A page puts the remote on itself when it appears; if it's the page
    // already showing (or doesn't), do it here.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _bar.hasFocus) _enterPage();
    });
  }

  Future<void> _pickGroup() async {
    final picked = await showGroupPicker(context);
    if (picked != null && mounted) AppScope.read(context).selectCategory(picked);
  }

  void _exitApp() {
    if (Platform.isAndroid) {
      SystemNavigator.pop();
    } else {
      exit(0);
    }
  }

  /// Back: to what's playing, full screen, from anywhere. With nothing
  /// playing, it goes to the tabs (and from the tabs, nowhere).
  void _onBack() {
    final app = AppScope.read(context);
    if (app.playback.current != null) {
      context.push('/watch');
    } else if (!_bar.hasFocus && !isCompact(context)) {
      _focusTabs();
    }
  }

  /// The remote's ≡ (Menu) button: to the tabs, or from them back into the page.
  void _onMenu() {
    if (isCompact(context)) return;
    _bar.hasFocus ? _enterPage() : _focusTabs();
  }

  Timer? _backHold;
  bool _backHeld = false;

  /// Back pressed: on release, to the show. Held about half a second: the
  /// tabs instead (the Shield remote's ≡ button belongs to the Shield).
  KeyEventResult _onBackKey(KeyEvent e) {
    if (e is KeyDownEvent) {
      _backHeld = false;
      _backHold?.cancel();
      _backHold = Timer(const Duration(milliseconds: 500), () {
        _backHeld = true;
        if (mounted && !isCompact(context)) _focusTabs();
      });
    } else if (e is KeyUpEvent) {
      final held = _backHeld || _backHold == null;
      _backHold?.cancel();
      _backHold = null;
      if (!held) _onBack();
    }
    return KeyEventResult.handled;
  }

  /// Up with nothing further up in the page: the tabs. Back: see _onBackKey.
  KeyEventResult _onPageKey(FocusNode node, KeyEvent e) {
    if (e.logicalKey == LogicalKeyboardKey.escape || e.logicalKey == LogicalKeyboardKey.goBack) {
      return _onBackKey(e);
    }
    if (e.logicalKey == LogicalKeyboardKey.contextMenu) {
      if (e is KeyDownEvent) _onMenu();
      return KeyEventResult.handled;
    }
    if (e.logicalKey != LogicalKeyboardKey.arrowUp || isCompact(context) || e is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final f = FocusManager.instance.primaryFocus;
    if (f != null && f.focusInDirection(TraversalDirection.up)) return KeyEventResult.handled;
    if (e is KeyDownEvent) _focusTabs();
    return KeyEventResult.handled;
  }

  Future<void> _settings() async {
    final app = AppScope.read(context);
    final group = app.categories.where((c) => c.id == app.selectedCategory).firstOrNull?.name ??
        'All channels';
    Widget item(IconData icon, String label, VoidCallback onTap,
            {bool autofocus = false, String? sub}) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: FocusTile(
            autofocus: autofocus,
            onSelect: onTap,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              Icon(icon, size: 22, color: Ui.dim),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, style: Ui.label),
                  if (sub != null)
                    Text(sub, style: Ui.caption, maxLines: 1, overflow: TextOverflow.ellipsis),
                ]),
              ),
            ]),
          ),
        );
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close',
      barrierColor: const Color(0x80000000),
      transitionDuration: Ui.medium,
      transitionBuilder: (c, a, _, child) => SlideTransition(
        position: Tween(begin: const Offset(0.12, 0), end: Offset.zero)
            .animate(CurvedAnimation(parent: a, curve: Ui.ease)),
        child: FadeTransition(opacity: a, child: child),
      ),
      pageBuilder: (c, _, __) {
        void then(VoidCallback f) {
          Navigator.pop(c);
          f();
        }

        return Align(
          alignment: Alignment.topRight,
          child: Material(
            color: Colors.transparent,
            child: Container(
              width: 400,
              margin: const EdgeInsets.fromLTRB(16, 72, 24, 16),
              padding: const EdgeInsets.fromLTRB(12, 18, 12, 12),
              decoration: BoxDecoration(
                color: Ui.panel,
                borderRadius: BorderRadius.circular(Ui.rXl),
                border: Border.all(color: Ui.line),
                boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 40)],
              ),
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Padding(
                      padding: EdgeInsets.fromLTRB(10, 0, 10, 8),
                      child: Text('Settings', style: Ui.heading),
                    ),
                    item(Icons.filter_list_rounded, 'Channel group', () => then(_pickGroup),
                        autofocus: true, sub: group),
                    if (app.serviceId != null)
                      item(Icons.live_tv_rounded, 'TV service',
                          () => then(() => showServicePicker(context)),
                          sub: app.serviceName),
                    if (app.direct)
                      item(Icons.image_outlined, 'Pictures and popularity',
                          () => then(() => showTmdbKeyDialog(context)),
                          sub: app.local.tmdbKey.isEmpty ? 'No TMDB key' : 'TMDB key set'),
                    item(Icons.refresh_rounded, 'Reload playlist', () => then(app.reload)),
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 6), child: Divider(height: 1)),
                    const VpnBadge(open: true),
                    item(Icons.logout_rounded, 'Sign out', () => then(app.signOut)),
                    if (!kIsWeb)
                      item(Icons.power_settings_new_rounded, 'Exit', () => then(_exitApp)),
                  ]),
            ),
          ),
        );
      },
    );
  }

  void _more() {
    final app = AppScope.read(context);
    void go(BuildContext sheet, VoidCallback f) {
      Navigator.pop(sheet);
      f();
    }

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const VpnBadge(open: true),
          ListTile(
            leading: const Icon(Icons.bookmark_rounded),
            title: const Text('My Shows'),
            onTap: () => go(sheet, () => _goPage(showsPage)),
          ),
          if (app.vod != null)
            ListTile(
              leading: const Icon(Icons.search_rounded),
              title: const Text('Search'),
              onTap: () => go(sheet, () => _goPage(searchPage)),
            ),
          ListTile(
            leading: const Icon(Icons.filter_list_rounded),
            title: const Text('Channel group'),
            onTap: () => go(sheet, _pickGroup),
          ),
          if (app.serviceId != null)
            ListTile(
              leading: const Icon(Icons.live_tv_rounded),
              title: const Text('TV service'),
              subtitle: Text(app.serviceName),
              onTap: () => go(sheet, () => showServicePicker(context)),
            ),
          if (app.direct)
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text('Pictures and popularity'),
              subtitle: Text(app.local.tmdbKey.isEmpty ? 'No TMDB key' : 'TMDB key set'),
              onTap: () => go(sheet, () => showTmdbKeyDialog(context)),
            ),
          ListTile(
            leading: const Icon(Icons.refresh_rounded),
            title: const Text('Reload playlist'),
            onTap: () => go(sheet, app.reload),
          ),
          ListTile(
            leading: const Icon(Icons.logout_rounded),
            title: const Text('Sign out'),
            onTap: () => go(sheet, app.signOut),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final compact = isCompact(context);
    final pages = ShellScope(
      back: _onBack,
      openMenu: _onMenu,
      goPage: _goPage,
      pickGroup: _pickGroup,
      tabsFocused: _tabsFocused,
      child: Focus(
        focusNode: _pages,
        onKeyEvent: _onPageKey,
        child: _pageStack(),
      ),
    );
    final Widget body;
    if (compact) {
      body = pages;
    } else {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TopBar(
          key: _barKey,
          scope: _bar,
          current: _index,
          tabs: [
            const TopTab(homePage, 'Home'),
            const TopTab(channelsPage, 'Live'),
            const TopTab(guidePage, 'Guide'),
            const TopTab(showsPage, 'My Shows'),
            if (app.vod != null) ...[
              const TopTab(moviesPage, 'Movies'),
              const TopTab(seriesPage, 'Series'),
            ],
            const TopTab(searchPage, 'Search', icon: Icons.search_rounded),
          ],
          onPage: _goPage,
          onDown: _enterPage,
          onSettings: _settings,
          onBack: _onBack,
          onMenu: _onMenu,
        ),
        const SizedBox(height: 10),
        Expanded(child: pages),
      ]);
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: ReminderHost(
          child: Scaffold(
        backgroundColor: background,
        bottomNavigationBar: compact
            ? CompactNav(currentIndex: _index, onPage: _goPage, onMore: _more, vod: app.vod != null)
            : null,
        body: SafeArea(
          bottom: false,
          child: Padding(padding: screenPadding(context), child: body),
        ),
      )),
    );
  }

  Widget _pageStack() => Stack(children: [
        for (var i = 0; i < widget.children.length; i++)
          Offstage(
            offstage: i != _index,
            // A hidden page must not keep the remote's focus, or the remote
            // keeps driving it while another page is on screen.
            child: ExcludeFocus(
              excluding: i != _index,
              child: TickerMode(enabled: i == _index, child: widget.children[i]),
            ),
          ),
      ]);
}
