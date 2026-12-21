import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/tv_home.dart';

void main() {
  Channel ch(int i, {String? url}) => Channel(
      id: 'id$i',
      number: i,
      name: 'Chan $i',
      url: url ?? 'http://user:secret@provider.example/live/user/secret/$i.ts',
      logo: 'http://192.168.1.20:8097/api/logo/id$i',
      categoryId: 'c',
      epgId: 'e$i');

  final now = DateTime(2026, 12, 21, 18, 30);

  test('keys are short, stable hex and differ per channel', () {
    final a = TvHome.keyOf('id1'), b = TvHome.keyOf('id2');
    expect(a, matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(a, TvHome.keyOf('id1'));
    expect(a, isNot(b));
  });

  test('payload: order kept, at most 12, guide window, no secrets', () {
    final favs = [for (var i = 15; i >= 1; i--) ch(i)];
    List<Programme> guide(Channel c) => [
          Programme(title: 'Old', description: '', start: DateTime(2026, 12, 21, 16), end: DateTime(2026, 12, 21, 17)),
          Programme(title: 'Grease', description: 'Musical.', start: DateTime(2026, 12, 21, 18), end: DateTime(2026, 12, 21, 19)),
          Programme(title: 'Far', description: '', start: DateTime(2026, 12, 23), end: DateTime(2026, 12, 23, 1)),
        ];
    final p = TvHome.payload(favs, guide, now, art: (c) => c.number.isEven ? 'art${c.number}' : null);
    expect(p.length, 12);
    expect([for (final x in p) x['name']], [for (var i = 15; i >= 4; i--) 'Chan $i']);
    expect(p.first['key'], TvHome.keyOf('id15'));
    expect(p.first.containsKey('art'), isFalse);
    expect(p[1]['art'], 'art14');
    final progs = p.first['progs'] as List;
    expect(progs.length, 1);
    expect((progs.single as Map)['t'], 'Grease');
    final json = jsonEncode(p);
    for (final bad in ['secret', 'provider.example', '192.168', 'http', 'id15']) {
      expect(json.contains(bad), isFalse, reason: 'payload must not contain "$bad"');
    }
  });

  test('no favourites publishes an empty list', () {
    expect(TvHome.payload(const [], (_) => const [], now), isEmpty);
  });
}
