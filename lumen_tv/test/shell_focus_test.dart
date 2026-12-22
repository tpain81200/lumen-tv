import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/app_state.dart';
import 'package:media_kit/media_kit.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/router.dart';
import 'package:lumen_tv/ui/guide_screen.dart';
import 'package:lumen_tv/ui/home_hub.dart';
import 'package:lumen_tv/ui/home_screen.dart';
import 'package:lumen_tv/ui/group_picker.dart';
import 'package:lumen_tv/ui/top_bar.dart';
import 'package:lumen_tv/ui/tv_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Moving between pages with the remote and the tabs along the top: the page
/// on screen must get the remote's focus every time, not only the first time.
void main() {
  testWidgets('tabs -> Live and Guide keep working; Menu, Up and Back reach the tabs', (tester) async {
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

    // Tabs: Home, Live, Guide, (Movies, Series,) Search.
    Future<void> pick(int tab) async {
      await key(LogicalKeyboardKey.contextMenu); // ≡ Menu: up to the tabs
      expect(focusedIn<TopBar>(), isNotNull, reason: 'Menu should reach the tabs');
      await key(LogicalKeyboardKey.arrowLeft, 6);
      await key(LogicalKeyboardKey.arrowRight, tab);
      await key(LogicalKeyboardKey.select);
    }

    expect(focusedIn<HomeHub>(), isNotNull, reason: 'Home opens with Watch focused');

    for (var round = 0; round < 3; round++) {
      await pick(1); // Live
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(focusedIn<HomeScreen>(), isNotNull, reason: 'round $round: channel list has focus');
      expect(focusedIn<GuideScreen>(), isNull);

      // Up from the top of the list reaches the tabs; Down comes back.
      await key(LogicalKeyboardKey.arrowUp, 3);
      expect(focusedIn<TopBar>(), isNotNull, reason: 'round $round: Up reaches the tabs (list)');
      await key(LogicalKeyboardKey.arrowDown);
      expect(focusedIn<HomeScreen>(), isNotNull, reason: 'round $round: Down returns (list)');

      // ≡ again from the tabs goes back into the page where you were.
      await key(LogicalKeyboardKey.contextMenu);
      expect(focusedIn<TopBar>(), isNotNull);
      await key(LogicalKeyboardKey.contextMenu);
      expect(focusedIn<HomeScreen>(), isNotNull, reason: 'round $round: Menu again returns');

      await pick(2); // Guide
      expect(focusedIn<GuideScreen>(), isNotNull, reason: 'round $round: guide has focus');
      // Back with nothing playing: the tabs.
      await key(LogicalKeyboardKey.arrowDown, 2);
      await key(LogicalKeyboardKey.escape);
      expect(focusedIn<TopBar>(), isNotNull, reason: 'round $round: Back, nothing playing');
      await key(LogicalKeyboardKey.arrowDown);
      await key(LogicalKeyboardKey.arrowUp, 4);
      expect(focusedIn<TopBar>(), isNotNull, reason: 'round $round: Up reaches the tabs (guide)');
      await key(LogicalKeyboardKey.arrowDown);
      expect(focusedIn<GuideScreen>(), isNotNull, reason: 'round $round: Down returns (guide)');
    }

    // Holding Back (half a second) reaches the tabs from deep in the guide,
    // and letting go there doesn't count as another Back.
    await pick(2);
    await key(LogicalKeyboardKey.arrowDown, 3);
    expect(focusedIn<GuideScreen>(), isNotNull);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 650));
    await settle(tester);
    expect(focusedIn<TopBar>(), isNotNull, reason: 'holding Back reaches the tabs');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(focusedIn<TopBar>(), isNotNull, reason: 'letting go stays on the tabs');
    await key(LogicalKeyboardKey.arrowDown);
    expect(focusedIn<GuideScreen>(), isNotNull);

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

    await pick(1); // Live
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
