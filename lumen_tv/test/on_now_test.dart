import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/my_tv.dart';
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

  test('each show once on Home, whichever channel it is on', () {
    Channel c(String id) => Channel(id: id, number: 1, name: id, url: '', categoryId: 'a');
    Programme p(String t, [String d = '']) =>
        Programme(title: t, description: d, start: DateTime(2026), end: DateTime(2027));
    OnNowCard card(String name, Channel ch, Programme p, [Set<String> also = const {}]) =>
        OnNowCard(name, Airing(ch, p), {ch.id, ...also});
    final o = OnceEach()..keep(c('nbc'), p('Jeopardy!'));
    expect(o.channel(c('tcm'), p('Jeopardy')), isFalse); // a favourite has it
    expect(o.card(card('Heat at Celtics', c('espn'), p('NBA Basketball', 'Heat at Celtics.'), {'abc'})), isTrue);
    expect(o.channel(c('abc'), p('NBA on ABC')), isFalse); // the same game
    expect(o.channel(c('tnt'), p('Heat at Celtics')), isFalse);
    expect(o.channel(c('fs1'), p('NBA Basketball', 'Kings at Suns.')), isTrue); // another
    expect(o.channel(c('usa'), p('Friends')), isTrue);
    expect(o.card(card('Friends', c('nick'), p('Friends'))), isFalse);
    expect(o.card(card('The Godfather', c('hbo'), p('The Godfather'))), isTrue);
    expect(o.card(card('Godfather', c('max'), p('The Godfather (1972)'))), isFalse);
    // Local news is a different programme on each station.
    expect(o.channel(c('w1'), p('News')), isTrue);
    expect(o.channel(c('w2'), p('News')), isTrue);
  });
}
