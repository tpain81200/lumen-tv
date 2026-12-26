import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/on_now.dart';

void main() {
  test("what's on now: one card each, on the channel that suits best", () {
    final byId = {
      for (final (id, n) in [
        ('1', 'USA ABC 10 WTEN ALBANY'), ('2', 'USA ESPN SD'), ('3', 'USA ESPN HD'), //
        ('4', 'USA NBC 5 WMAQ CHICAGO'),
      ])
        id: Channel(id: id, number: 1, name: n, url: '', categoryId: 'a')
    };
    Map<String, dynamic> l(List<String> c) => {'t': 'NBA Basketball', 'd': '', 's': 0, 'e': 9, 'c': c};
    final j = {
      'games': [
        {'n': 'Heat at Celtics', 'l': [l(['1', '9']), l(['2', '3'])]},
        {'n': 'Gone', 'l': [l(['9'])]},
      ],
      'movies': [
        {'n': 'Shrek', 'l': [l(['3', '4'])]},
      ],
      'more': 1,
    };
    var r = OnNow.parse(j, byId, (_) => 0);
    expect(r.games.map((c) => '${c.name} ${c.channel.id}'), ['Heat at Celtics 3']);
    expect(r.games.single.channelIds, {'1', '9', '2', '3'});
    expect(r.movies.single.channel.id, '4'); // 3 already has a card
    expect(r.shows, isEmpty);
    expect(r.more, isTrue);
    // A station they watch wins.
    r = OnNow.parse(j, byId, (c) => c.id == '1' ? 50000 : 0);
    expect(r.games.single.channel.id, '1');
  });
}
