import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/app_state.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/router.dart';
import 'package:lumen_tv/ui/tv_widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Favourites keep the user's order, and can be moved with the remote.
void main() {
  Future<AppState> setUp() async {
    SharedPreferences.setMockInitialValues({});
    MediaKit.ensureInitialized();
    final state = AppState();
    await state.init();
    state.debugSetLibrary(Library([
      Category('g', 'Group')
    ], [
      for (var i = 1; i <= 5; i++)
        Channel(id: 'c$i', number: i, name: 'Chan $i', url: 'http://x/$i', categoryId: 'g'),
    ]));
    state.signedIn = true;
    return state;
  }

  List<String> order(AppState s) => [for (final c in s.channelsFor(AppState.favId)) c.name];

  testWidgets('favourites are in the order added, and move up and down', (tester) async {
    final s = await setUp();
    final byId = {for (final c in s.channelsFor(AppState.allId)) c.id: c};
    for (final id in ['c3', 'c1', 'c5']) {
      s.toggleFavorite(byId[id]!);
    }
    expect(order(s), ['Chan 3', 'Chan 1', 'Chan 5']);
    expect(s.moveFavorite('c5', -2), isTrue);
    expect(order(s), ['Chan 5', 'Chan 3', 'Chan 1']);
    expect(s.moveFavorite('c5', -1), isFalse, reason: 'already first');
    expect(s.moveFavorite('c3', 1), isTrue);
    expect(order(s), ['Chan 5', 'Chan 1', 'Chan 3']);
    // Saved for the next start.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('favorites'), ['c5', 'c1', 'c3']);
    await tester.pump(const Duration(seconds: 2)); // let the server push timer run
  });

  testWidgets('hold OK in Favourites, Move, Down twice, OK', (tester) async {
    debugPointerUi = false;
    addTearDown(() => debugPointerUi = null);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final s = await setUp();
    final byId = {for (final c in s.channelsFor(AppState.allId)) c.id: c};
    for (final id in ['c1', 'c2', 'c3']) {
      s.toggleFavorite(byId[id]!);
    }
    s.selectCategory(AppState.favId);
    await tester.pumpWidget(AppScope(state: s, child: MaterialApp.router(routerConfig: buildRouter(s))));
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    // Open the channel list from the menu (the app starts on the guide).
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle();
    final first = find.text('Chan 1');
    expect(first, findsWidgets);
    // Focus the first favourite and hold OK.
    Focus.of(tester.element(first.last)).requestFocus();
    await settle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 700)));
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await settle();
    expect(find.text('Move'), findsOneWidget, reason: 'the favourite menu opens');
    await tester.sendKeyEvent(LogicalKeyboardKey.select); // Move has focus
    await settle();
    expect(find.text('↑ ↓ move · OK done'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle();
    expect(order(s), ['Chan 2', 'Chan 3', 'Chan 1']);
    expect(find.text('↑ ↓ move · OK done'), findsOneWidget, reason: 'still moving the same channel');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle();
    expect(find.text('↑ ↓ move · OK done'), findsNothing, reason: 'OK finishes');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle();
    expect(order(s), ['Chan 2', 'Chan 3', 'Chan 1'], reason: 'Up just moves the selection now');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}
