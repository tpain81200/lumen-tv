import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/ui/tv_widgets.dart';

void main() {
  testWidgets('Left and Right stop at the ends of a row; Up and Down change rows', (t) async {
    final nodes = [
      for (var r = 0; r < 3; r++) [for (var i = 0; i < 12; i++) FocusNode(debugLabel: '$r-$i')]
    ];
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(children: [
          for (final (r, row) in nodes.indexed)
            RowFocus(
              child: SizedBox(
                height: 120,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  // Rows of different lengths, the middle one shortest.
                  itemCount: r == 1 ? 2 : 12,
                  separatorBuilder: (_, __) => const SizedBox(width: 16),
                  itemBuilder: (_, i) => SizedBox(
                    width: 236,
                    child: FocusTile(focusNode: row[i], onSelect: () {}, child: Text('$r-$i')),
                  ),
                ),
              ),
            ),
        ]),
      ),
    ));
    Future<String?> press(LogicalKeyboardKey k, [int n = 1]) async {
      for (var i = 0; i < n; i++) {
        await t.sendKeyEvent(k);
        await t.pumpAndSettle();
      }
      return FocusManager.instance.primaryFocus?.debugLabel;
    }

    nodes[1][0].requestFocus();
    await t.pumpAndSettle();
    expect(await press(LogicalKeyboardKey.arrowLeft, 2), '1-0');
    expect(await press(LogicalKeyboardKey.arrowRight), '1-1');
    expect(await press(LogicalKeyboardKey.arrowRight, 3), '1-1');
    expect(await press(LogicalKeyboardKey.arrowLeft, 3), '1-0');
    expect(await press(LogicalKeyboardKey.arrowDown), '2-0');
    expect(await press(LogicalKeyboardKey.arrowRight, 15), '2-11'); // scrolls all the way
    expect(await press(LogicalKeyboardKey.arrowLeft, 15), '2-0');
    expect(await press(LogicalKeyboardKey.arrowUp, 2), '0-0');
  });
}
