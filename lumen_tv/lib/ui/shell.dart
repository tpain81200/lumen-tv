import 'dart:io' show Platform, exit;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import 'group_picker.dart';
import 'service_picker.dart';
import 'sidebar.dart';
import 'tv_widgets.dart';

/// Page indexes in the shell (also the order of the routes in router.dart).
const guidePage = 0, channelsPage = 1, searchPage = 2;

/// What the pages need from the shell around them.
class ShellScope extends InheritedWidget {
  final VoidCallback openMenu;
  final ValueChanged<int> goPage;
  final Future<void> Function() pickGroup;

  /// The remote's Back button (see _AppShellState._onBack).
  final VoidCallback back;

  const ShellScope({
    super.key,
    required this.back,
    required this.openMenu,
    required this.goPage,
    required this.pickGroup,
    required super.child,
  });

  static ShellScope? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ShellScope>();

  @override
  bool updateShouldNotify(ShellScope old) => false;
}

/// The app frame: the sidebar (or the phone's bottom bar) is built once and
/// stays; the guide, channel list and search live side by side and switch
/// instantly, each keeping its scroll position and selection. Only the visible
/// page has tickers running, so its video surface is the one that plays.
class AppShell extends StatefulWidget {
  final StatefulNavigationShell shell;
  final List<Widget> children;

  const AppShell({super.key, required this.shell, required this.children});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final _menuOpen = ValueNotifier(false);
  final _menuFirst = FocusNode(debugLabel: 'menu-first');

  int get _index => widget.shell.currentIndex;

  @override
  void dispose() {
    _menuOpen.dispose();
    _menuFirst.dispose();
    super.dispose();
  }

  void _openMenu() => _menuFirst.requestFocus();

  void _goPage(int i) => widget.shell.goBranch(i, initialLocation: i == _index);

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

  /// TV remote Back: close the menu if it's open; otherwise return to the
  /// show that's playing (full screen); with nothing playing, open the menu.
  void _onBack() {
    final app = AppScope.read(context);
    if (_menuOpen.value) {
      FocusManager.instance.primaryFocus?.focusInDirection(TraversalDirection.right);
    } else if (app.playback.current != null) {
      context.push('/watch');
    } else {
      _openMenu();
    }
  }

  void _more() {
    final app = AppScope.read(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: surface,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const VpnBadge(open: true),
          if (app.serviceId != null)
            ListTile(
              leading: const Icon(Icons.live_tv),
              title: const Text('TV service'),
              subtitle: Text(app.serviceName),
              onTap: () {
                Navigator.pop(sheet);
                showServicePicker(context);
              },
            ),
          ListTile(
            leading: const Icon(Icons.refresh),
            title: const Text('Reload playlist'),
            onTap: () {
              Navigator.pop(sheet);
              app.reload();
            },
          ),
          ListTile(
              leading: const Icon(Icons.logout),
              title: const Text('Sign out'),
              onTap: () {
                Navigator.pop(sheet);
                app.signOut();
              },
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
      openMenu: _openMenu,
      goPage: _goPage,
      pickGroup: _pickGroup,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onPageKey,
        child: _pageStack(),
      ),
    );
    return _frame(context, app, compact, pages);
  }

  /// Left with nowhere further left to go opens the menu, on every page.
  KeyEventResult _onPageKey(FocusNode node, KeyEvent e) {
    if (e.logicalKey != LogicalKeyboardKey.arrowLeft || isCompact(context)) {
      return KeyEventResult.ignored;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final f = FocusManager.instance.primaryFocus;
    if (f != null && f.focusInDirection(TraversalDirection.left)) return KeyEventResult.handled;
    if (e is KeyDownEvent) _openMenu();
    return KeyEventResult.handled;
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

  Widget _frame(BuildContext context, AppState app, bool compact, Widget pages) {
    final Widget body;
    if (compact) {
      body = pages;
    } else {
      final group = app.categories.where((c) => c.id == app.selectedCategory).firstOrNull?.name ??
          'All channels';
      final sidebar = AppSidebar(
        open: _menuOpen,
        items: [
          SidebarItem(Icons.search, 'Search', () => _goPage(searchPage),
              active: _index == searchPage, focusNode: _menuFirst),
          SidebarItem(Icons.view_timeline, 'TV guide', () => _goPage(guidePage),
              active: _index == guidePage),
          SidebarItem(Icons.list, 'Channel list', () => _goPage(channelsPage),
              active: _index == channelsPage),
          SidebarItem(Icons.filter_list, 'Group: $group', _pickGroup),
          if (app.serviceId != null)
            SidebarItem(Icons.live_tv, 'Service: ${app.serviceName}',
                () => showServicePicker(context)),
          SidebarItem(Icons.refresh, 'Reload playlist', app.reload),
        ],
        status: (labels) => VpnBadge(labels: labels),
        bottomItems: [
          SidebarItem(Icons.logout, 'Sign out', app.signOut),
          if (!kIsWeb) SidebarItem(Icons.power_settings_new, 'Exit', _exitApp),
        ],
      );
      body = Stack(children: [
        Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(width: AppSidebar.railW + 16),
          Expanded(child: pages),
        ]),
        Positioned(left: 0, top: 0, bottom: 0, child: sidebar),
      ]);
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: Scaffold(
        backgroundColor: background,
        bottomNavigationBar: compact
            ? CompactNav(
                currentIndex: _index,
                onPage: _goPage,
                onGroups: _pickGroup,
                onMore: _more,
              )
            : null,
        body: SafeArea(
          bottom: false,
          child: Padding(padding: screenPadding(context), child: body),
        ),
      ),
    );
  }
}
