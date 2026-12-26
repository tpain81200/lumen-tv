import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/my_tv.dart';
import 'package:lumen_tv/pictures.dart';

Channel ch(String id, String name, [String cat = 'a']) =>
    Channel(id: id, number: 1, name: name, url: '', categoryId: cat);

void main() {
  final at = DateTime.fromMillisecondsSinceEpoch(1700000000000);
  final p = Programme(title: 'Game', description: '', start: at, end: at);

  testWidgets('pictures: asked for together, once, and again while being looked up', (t) async {
    final s = PictureStore();
    final asked = <Map<String, dynamic>>[];
    var ready = false, told = 0;
    s.addListener(() => told++);
    s.ask = (b) async {
      asked.add(b);
      return {
        'items': [
          for (final i in b['items'] as List)
            i[0] == '1'
                ? {
                    'v': [
                      {'n': 'Chicago Bears', 'l': 'aa', 'c': '0b1c3a'},
                      {'n': 'Green Bay Packers', 'l': 'bb'},
                    ]
                  }
                : 0
        ],
        'shows': [
          for (final _ in b['shows'] as List) ready ? {'p': 'cc'} : null
        ],
      };
    };
    for (var i = 0; i < 3; i++) {
      expect(s.of(ch('1', 'x'), p), isNull);
      s.of(ch('2 b', 'y'), p);
      s.ofShow('Cops');
    }
    await t.pump(const Duration(milliseconds: 100));
    expect(asked.single, {
      'items': [
        ['1', 1700000000000],
        ['2 b', 1700000000000]
      ],
      'shows': ['Cops']
    });
    final game = s.of(ch('1', 'x'), p)!;
    expect(game.teams.map((t) => t.color), [0x0b1c3a, null]);
    expect(s.of(ch('2 b', 'y'), p), isNull); // there is none
    ready = true;
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(milliseconds: 100));
    expect(s.ofShow('Cops')!.picture, contains('/api/vod/img/cc'));
    expect(asked.length, 2); // only the missing one again
    expect(asked.last['items'], isEmpty);
    expect(told, 2);
  });

  testWidgets('an older server without pictures is asked once', (t) async {
    final s = PictureStore();
    var n = 0;
    s.ask = (_) async {
      n++;
      return null;
    };
    s.ofShow('A');
    await t.pump(const Duration(milliseconds: 100));
    s.ofShow('B');
    await t.pump(const Duration(seconds: 10));
    expect(n, 1);
  });

  test('what a 24/7 channel plays', () {
    final n = NonStopChannels(Library(const [
      Category('a', '24/7 SHOWS'),
      Category('b', 'USA'),
    ], [
      ch('1', '24/7 Cops (1989)'),
      ch('2', 'Top Gear US'),
      ch('3', 'CNN', 'b'),
    ]));
    expect(n.showOn(ch('1', '')), 'Cops');
    expect(n.showOn(ch('2', '')), 'Top Gear');
    expect(n.showOn(ch('3', '')), isNull);
  });
}
