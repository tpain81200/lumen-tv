import 'dart:io';

import 'package:lumen_server/prefs.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('lumen-prefs'));
  tearDown(() => dir.delete(recursive: true));

  test('add/remove persist across restarts', () async {
    final a = PrefsStore(dir.path);
    await a.load();
    expect(await a.apply('favorites', ['101', 'hdeadbeef'], true), isNull);
    expect(await a.apply('pinnedGroups', ['7'], true), isNull);
    expect(await a.apply('favorites', ['101'], false), isNull);

    final b = PrefsStore(dir.path);
    await b.load();
    expect(b.toJson()['favorites'], ['hdeadbeef']);
    expect(b.toJson()['pinnedGroups'], ['7']);
  });

  test('two devices editing do not overwrite each other', () async {
    final s = PrefsStore(dir.path);
    await Future.wait([
      s.apply('favorites', ['1'], true),
      s.apply('favorites', ['2'], true),
      s.apply('pinnedGroups', ['g'], true),
    ]);
    final r = PrefsStore(dir.path);
    await r.load();
    expect(r.toJson()['favorites'], ['1', '2']);
    expect(r.toJson()['pinnedGroups'], ['g']);
  });

  test('replaces a whole list, in order, and keeps it', () async {
    final dir = await Directory.systemTemp.createTemp('prefs-replace');
    addTearDown(() => dir.delete(recursive: true));
    final s = PrefsStore(dir.path);
    await s.load();
    expect(await s.replace('guideGroups', ['__fav', '12', '__all']), isNull);
    expect(await s.replace('guideGroups', ['12', '__all']), isNull);
    expect(await s.replace('guideGroups', ['../x']), 'bad id');
    expect(await s.replace('nope', ['a']), 'unknown list');
    final again = PrefsStore(dir.path);
    await again.load();
    expect(again.toJson()['guideGroups'], ['12', '__all']);
  });

  test('keeps the order items were added in, and reorders', () async {
    final s = PrefsStore(dir.path);
    await s.apply('favorites', ['c'], true);
    await s.apply('favorites', ['a'], true);
    await s.apply('favorites', ['b'], true);
    expect(s.toJson()['favorites'], ['c', 'a', 'b']);
    expect(await s.reorder('favorites', ['b', 'zz', 'c']), isNull);
    expect(s.toJson()['favorites'], ['b', 'c', 'a']); // unknown ids ignored, the rest kept after
    final t = PrefsStore(dir.path);
    await t.load();
    expect(t.toJson()['favorites'], ['b', 'c', 'a']);
    expect(await s.reorder('favorites', ['../x']), 'bad id');
    expect(await s.reorder('passwords', ['a']), 'unknown list');
  });

  test('rejects unknown lists and bad ids; survives a damaged file', () async {
    final s = PrefsStore(dir.path);
    expect(await s.apply('passwords', ['x'], true), isNotNull);
    expect(await s.apply('favorites', ['../etc/passwd'], true), 'bad id');
    await File('${dir.path}/prefs.json').writeAsString('{not json');
    final t = PrefsStore(dir.path);
    await t.load();
    expect(t.toJson()['favorites'], isEmpty);
  });
}
