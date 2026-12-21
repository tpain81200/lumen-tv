import 'dart:convert';

import 'package:test/test.dart';
import 'package:lumen_core/sources/adult_filter.dart';
import 'package:lumen_core/sources/m3u.dart';
import 'package:lumen_core/sources/xtream.dart';

void main() {
  test('matches adult group and channel names', () {
    for (final s in [
      'Adult', 'ADULTS', 'XXX', 'XXX Premium', 'Porn', 'PORNO HD', '18+', 'FOR ADULTS +18',
      'US| 18 +', 'X-Rated', 'Erotic TV', 'Sex Movies', 'Playboy TV', 'Hustler HD',
      'Brazzers TV', 'Dorcel TV', 'Penthouse Gold', 'Redlight HD', 'NSFW',
    ]) {
      expect(looksAdult(s), isTrue, reason: s);
    }
  });

  test('does not block ordinary channels', () {
    for (final s in [
      'Adult Swim', 'UK: BBC Essex', 'Sussex News', 'Sky Sports', 'Movies 4K', 'Kids',
      'ESPN 2', 'Channel 18', 'TV 1800', 'Sexton Live', 'Expo TV', 'Discovery',
    ]) {
      expect(looksAdult(s), isFalse, reason: s);
    }
  });

  test('xtream: drops adult categories, their streams, flagged and named streams', () {
    final cats = jsonEncode([
      {'category_id': '1', 'category_name': 'News'},
      {'category_id': '2', 'category_name': 'XXX | Adults'},
      {'category_id': '3', 'category_name': 'Misc', 'is_adult': '1'},
    ]);
    final streams = jsonEncode([
      {'num': 1, 'name': 'BBC News', 'stream_id': 1, 'category_id': '1'},
      {'num': 2, 'name': 'Some Channel', 'stream_id': 2, 'category_id': '2'},
      {'num': 3, 'name': 'Other', 'stream_id': 3, 'category_id': '3'},
      {'num': 4, 'name': 'Flagged', 'stream_id': 4, 'category_id': '1', 'is_adult': 1},
      {'num': 5, 'name': 'Playboy TV', 'stream_id': 5, 'category_id': '1'},
      {'num': 6, 'name': 'Adult Swim', 'stream_id': 6, 'category_id': '1'},
    ]);
    final lib = parseXtreamLive([cats, streams, 'http://h/', 'u', 'p', 'ts']);
    expect(lib.categories.map((c) => c.name), ['News']);
    expect(lib.channels.map((c) => c.name), ['BBC News', 'Adult Swim']);
    expect(lib.channels.map((c) => c.number), [1, 2]);
  });

  test('m3u: drops adult groups and names', () {
    const text = '''#EXTM3U
#EXTINF:-1 group-title="News",BBC News
http://h/1.ts
#EXTINF:-1 group-title="FOR ADULTS 18+",Anything
http://h/2.ts
#EXTINF:-1 group-title="Entertainment",Hustler HD
http://h/3.ts
#EXTINF:-1 tvg-name="XXX Gold" group-title="Entertainment",Gold
http://h/4.ts
''';
    final lib = parseM3u(text);
    expect(lib.channels.map((c) => c.name), ['BBC News']);
    expect(lib.categories.map((c) => c.name), ['News']);
  });
}
