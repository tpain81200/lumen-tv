import 'package:test/test.dart';
import 'package:lumen_core/models.dart';
import 'package:lumen_core/search.dart';

Channel ch(int n, String name, [String cat = 'c']) =>
    Channel(id: '$n', number: n, name: name, url: 'u$n', categoryId: cat);

void main() {
  final index = [
    SearchableChannel(ch(1, 'US| ESPN FHD'), 'USA Sports'),
    SearchableChannel(ch(2, 'US| ESPN 2 HD'), 'USA Sports'),
    SearchableChannel(ch(3, 'UK: Sky Sports Main Event [4K]'), 'UK Sports'),
    SearchableChannel(ch(4, 'BBC One London'), 'UK Entertainment'),
    SearchableChannel(ch(5, 'Discovery Channel'), 'Documentary'),
    SearchableChannel(ch(101, 'CNN International'), 'News'),
  ];
  List<String> names(String q) => searchChannels(q, index).map((h) => h.channel.name).toList();

  test('ignores prefixes, quality tags and case; exact core name ranks first', () {
    expect(names('espn').first, 'US| ESPN FHD');
    expect(names('ESPN 2').first, 'US| ESPN 2 HD');
  });

  test('word-prefix matching across words', () {
    expect(names('sky main'), ['UK: Sky Sports Main Event [4K]']);
    expect(names('bbc lon'), ['BBC One London']);
  });

  test('one typo is forgiven', () {
    expect(names('discovry'), ['Discovery Channel']);
    expect(names('internatonal'), ['CNN International']);
  });

  test('channel number finds that channel first', () {
    expect(names('101').first, 'CNN International');
  });

  test('group name finds its channels, ranked after name matches', () {
    final r = names('sports');
    expect(r.first, 'UK: Sky Sports Main Event [4K]');
    expect(r, containsAll(['US| ESPN FHD', 'US| ESPN 2 HD']));
  });

  test('no match for unrelated text', () {
    expect(names('zzzz'), isEmpty);
  });

  test('programme search: live first, upcoming within a day', () {
    final now = DateTime(2026, 12, 4, 20);
    final c = ch(9, 'Movies');
    Programme p(String t, int startH, int endH) => Programme(
        title: t, description: '', start: now.add(Duration(hours: startH)), end: now.add(Duration(hours: endH)));
    final hits = searchProgrammes('star wars', [
      (c, [p('Star Wars: A New Hope', 2, 4), p('Star Wars Rebels', -1, 1), p('Old Star Wars', -5, -3), p('Star Wars Later', 30, 32)])
    ], now);
    expect(hits.map((h) => h.programme.title), ['Star Wars Rebels', 'Star Wars: A New Hope']);
  });
}
