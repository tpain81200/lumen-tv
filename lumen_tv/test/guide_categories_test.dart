import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/app_state.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/ui/guide_categories.dart';
import 'package:lumen_tv/ui/guide_screen.dart';
import 'package:lumen_tv/ui/tv_widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Left at the start goes up to the categories; Edit rearranges them', (tester) async {
    debugPointerUi = false;
    addTearDown(() => debugPointerUi = null);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'favCategories': ['c', 'b'],
      'favorites': ['1'],
    });
    MediaKit.ensureInitialized();
    final state = AppState();
    await state.init();
    state.debugSetLibrary(Library(const [
      Category('a', 'Aaa'),
      Category('b', 'Bbb'),
      Category('c', 'Ccc'),
      Category('d', 'Ddd'),
    ], [
      for (final (i, g) in ['a', 'b', 'c', 'd'].indexed)
        Channel(id: '$i', number: i, name: 'Ch $i', url: 'http://x/$i', categoryId: g),
    ]));
    state.signedIn = true;
    await tester.pumpWidget(
        AppScope(state: state, child: const MaterialApp(home: Scaffold(body: GuideScreen()))));
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> key(LogicalKeyboardKey k, [int n = 1]) async {
      for (var i = 0; i < n; i++) {
        await tester.sendKeyEvent(k);
        await settle();
      }
    }

    String focus() => FocusManager.instance.primaryFocus?.debugLabel ?? '';
    List<String> shown() => [
          for (final id in state.guideCategories)
            if (state.channelsFor(id).isNotEmpty) id
        ];

    await settle();
    expect(focus(), 'guide-grid');
    expect(shown(), ['__all', '__fav', 'c', 'b']);
    await key(LogicalKeyboardKey.arrowDown, 2);

    // One programme later and back is still in the guide; once more leaves it.
    await key(LogicalKeyboardKey.arrowRight);
    await key(LogicalKeyboardKey.arrowLeft);
    expect(focus(), 'guide-grid');
    // Holding Left stops at the edge.
    await key(LogicalKeyboardKey.arrowRight, 2);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
    for (var i = 0; i < 6; i++) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
    await settle();
    expect(focus(), 'guide-grid');
    await key(LogicalKeyboardKey.arrowLeft);
    expect(focus(), 'guide-chip');
    await key(LogicalKeyboardKey.arrowDown);
    expect(focus(), 'guide-grid');

    // Along to Edit, the last button.
    await key(LogicalKeyboardKey.arrowLeft);
    await key(LogicalKeyboardKey.arrowRight, 8);
    await key(LogicalKeyboardKey.select);
    expect(find.byType(GuideCategoriesDialog), findsOneWidget);

    // Hold OK on Bbb, move it up two, put it down.
    await key(LogicalKeyboardKey.arrowDown, 4);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 650));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await settle();
    await key(LogicalKeyboardKey.arrowUp, 3);
    await key(LogicalKeyboardKey.select);
    expect(shown(), ['__all', 'b', '__fav', 'c']);
    // Hide Favourites (now below it), and show Aaa.
    await key(LogicalKeyboardKey.arrowDown);
    await key(LogicalKeyboardKey.select);
    expect(shown(), ['__all', 'b', 'c']);
    state.showOnGuide('a', true);
    expect(shown(), ['__all', 'b', 'c', 'a']);
    // Pinned groups follow the same order in the other lists.
    expect(
        [for (final c in state.categories) c.id].where((id) => id == 'b' || id == 'c'), ['b', 'c']);
    state.showOnGuide('__all', false);
    expect(shown().first, '__all');
    state.resetGuide();
    expect(shown(), ['__all', '__fav', 'c', 'b']);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}
