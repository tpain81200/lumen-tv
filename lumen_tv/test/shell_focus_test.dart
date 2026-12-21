import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/app_state.dart';
import 'package:media_kit/media_kit.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/router.dart';
import 'package:lumen_tv/ui/guide_screen.dart';
import 'package:lumen_tv/ui/home_screen.dart';
import 'package:lumen_tv/ui/group_picker.dart';
import 'package:lumen_tv/ui/sidebar.dart';
import 'package:lumen_tv/ui/tv_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Switching pages from the sidebar with the remote: the page on screen must
/// get the remote's focus every time, not only the first time.
void main() {
  testWidgets('sidebar -> channel list keeps working after visiting the guide', (tester) async {
    debugPointerUi = false; // behave like the TV app
    addTearDown(() => debugPointerUi = null);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    MediaKit.ensureInitialized();

    final state = AppState();
    await state.init();
    state.debugSetLibrary(Library(
      [Category('news', 'News'), Category('sports', 'Sports')],
      [
        Channel(id: 'a', number: 1, name: 'Alpha', url: 'http://x/a', categoryId: 'news'),
        Channel(id: 'b', number: 2, name: 'Bravo', url: 'http://x/b', categoryId: 'news'),
        for (var i = 1; i <= 8; i++)
          Channel(
              id: 's$i',
              number: 10 + i,
              name: 'Sport $i',
              url: 'http://x/s$i',
              categoryId: 'sports'),
      ],
    ));
    state.signedIn = true;
    state.notifyListeners();

    await tester.pumpWidget(AppScope(
      state: state,
      child: MaterialApp.router(routerConfig: buildRouter(state)),
    ));
    await settle(tester);

    Element? focusedIn<T extends Widget>() {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx == null) return null;
      Element? hit;
      (ctx as Element).visitAncestorElements((e) {
        if (e.widget is T) {
          hit = e;
          return false;
        }
        return true;
      });
      return hit;
    }

    Future<void> key(LogicalKeyboardKey k, [int times = 1]) async {
      for (var i = 0; i < times; i++) {
        await tester.sendKeyEvent(k);
        await settle(tester);
      }
    }

    // Menu items: Search, TV guide, Channel list, ...
    Future<void> pick(int item) async {
      await key(LogicalKeyboardKey.escape); // Back opens the menu
      expect(focusedIn<AppSidebar>(), isNotNull, reason: 'Back should open the menu');
      await key(LogicalKeyboardKey.arrowDown, item);
      await key(LogicalKeyboardKey.select);
    }

    expect(focusedIn<GuideScreen>(), isNotNull);

    for (var round = 0; round < 3; round++) {
      await pick(2); // Channel list
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(focusedIn<HomeScreen>(), isNotNull, reason: 'round $round: channel list has focus');
      expect(focusedIn<GuideScreen>(), isNull);

      // Left from the leftmost item opens the menu; Right closes it again.
      await key(LogicalKeyboardKey.arrowLeft, 3);
      expect(focusedIn<AppSidebar>(), isNotNull, reason: 'round $round: Left opens menu (list)');
      await key(LogicalKeyboardKey.arrowRight);
      expect(focusedIn<HomeScreen>(), isNotNull, reason: 'round $round: Right closes menu (list)');

      await pick(1); // TV guide
      expect(focusedIn<GuideScreen>(), isNotNull, reason: 'round $round: guide has focus');
      await key(LogicalKeyboardKey.arrowLeft, 3);
      expect(focusedIn<AppSidebar>(), isNotNull, reason: 'round $round: Left opens menu (guide)');
      await key(LogicalKeyboardKey.arrowRight);
      expect(focusedIn<GuideScreen>(), isNotNull,
          reason: 'round $round: Right closes menu (guide)');
    }

    // Channel list: pick the Sports group, then Right goes to its FIRST
    // channel, not the one that happens to sit beside the group on screen.
    String focusedText() {
      final ctx = FocusManager.instance.primaryFocus?.context as Element?;
      final texts = <String>[];
      void walk(Element e) {
        if (e.widget is Text) texts.add((e.widget as Text).data ?? '');
        e.visitChildElements(walk);
      }

      if (ctx != null) walk(ctx);
      return texts.join(' ');
    }

    await pick(2); // Channel list
    bool onGroup() =>
        focusedIn<GroupTile>() != null ||
        FocusManager.instance.primaryFocus?.context?.widget is GroupTile;
    if (!onGroup()) await key(LogicalKeyboardKey.arrowLeft); // onto the groups
    expect(onGroup(), isTrue, reason: 'Left from a channel goes to the groups');
    for (var i = 0; i < 8 && !focusedText().contains('Sports'); i++) {
      await key(LogicalKeyboardKey.arrowDown);
    }
    expect(focusedText(), contains('Sports'));
    await key(LogicalKeyboardKey.arrowRight);
    expect(focusedText(), contains('Sport 1'), reason: 'Right from a group: its first channel');
    await key(LogicalKeyboardKey.arrowDown, 3);
    await key(LogicalKeyboardKey.arrowLeft);
    await key(LogicalKeyboardKey.select); // OK on the group does the same
    expect(focusedText(), contains('Sport 1'), reason: 'OK on a group: its first channel');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}
