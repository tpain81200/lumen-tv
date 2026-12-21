import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/app_state.dart';
import 'package:lumen_tv/server_api.dart';
import 'package:lumen_tv/ui/login_screen.dart';
import 'package:lumen_tv/ui/tv_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('D-pad Down/Up moves between the sign-in fields', (tester) async {
    debugPointerUi = false; // behave like the TV app
    addTearDown(() => debugPointerUi = null);
    SharedPreferences.setMockInitialValues({});
    final state = AppState();
    await state.init();
    expect(state.signedIn, isFalse); // no server saved yet
    await tester.pumpWidget(AppScope(state: state, child: const MaterialApp(home: LoginScreen())));
    await tester.pumpAndSettle();

    bool focused(int i) =>
        tester.widget<EditableText>(find.byType(EditableText).at(i)).focusNode.hasFocus;
    String text(int i) => tester.widget<EditableText>(find.byType(EditableText).at(i)).controller.text;

    expect(text(0), ''); // no server address built in
    expect(focused(1), isTrue); // username has focus on open
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(focused(2), isTrue); // password
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(focused(0), isTrue); // server address

    // Browsing with the D-pad doesn't open the keyboard; OK does.
    bool readOnly(int i) => tester.widget<EditableText>(find.byType(EditableText).at(i)).readOnly;
    expect(readOnly(0), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(readOnly(0), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(readOnly(0), isTrue);
  });

  test('server addresses: names use https, bare IPs use http', () {
    expect(ServerApi.parseAddress('tv.example.com').toString(), 'https://tv.example.com/');
    expect(ServerApi.parseAddress('192.168.1.20:8097').toString(), 'http://192.168.1.20:8097/');
    expect(ServerApi.parseAddress('https://tv.example.com/watch').toString(),
        'https://tv.example.com/');
    expect(ServerApi.parseAddress('  '), isNull);
  });
}
