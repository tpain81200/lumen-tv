import 'dart:convert';
import 'dart:io';

import 'package:lumen_core/models.dart';
import 'package:lumen_core/now/games.dart';
import 'package:lumen_core/now/scores.dart';
import 'package:lumen_core/now/teams.dart';
import 'package:test/test.dart';

/// Eastern (winter) time.
DateTime et(String at) =>
    DateTime.parse('${at.replaceFirst(' ', 'T')}:00Z').add(const Duration(hours: 5));
Programme p(String title, String at, int minutes, [String description = '']) => Programme(
    title: title,
    description: description,
    start: et(at),
    end: et(at).add(Duration(minutes: minutes)));
Channel c(String id) => Channel(id: id, number: 1, name: id, url: '', categoryId: 'a');

void main() {
  late HttpServer web;
  final asked = <String>[];
  // Day to games: teams, start, state.
  final boards = <String, List<(String, String, String, String)>>{};
  var status = 200;

  setUp(() async {
    asked.clear();
    boards.clear();
    status = 200;
    web = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    web.listen((r) async {
      final q = r.uri.queryParameters;
      final key = '${r.uri.path.replaceAll(RegExp(r'^/|/scoreboard$'), '')} ${q['dates']}';
      asked.add('$key${q['groups'] == null ? '' : ' g${q['groups']}'}');
      r.response.statusCode = status;
      r.response.write(jsonEncode({
        'events': [
          {'odd': 1},
          for (final (a, b, at, state) in boards[key] ?? const <(String, String, String, String)>[])
            {
              'date': et(at).toIso8601String(),
              'status': {'type': {'state': state, 'shortDetail': state == 'post' ? 'Final' : '3:21 - 4th'}},
              'competitions': [
                {
                  'competitors': [
                    {'team': {'displayName': b, 'abbreviation': 'HOM'}, 'score': '92'},
                    {'team': {'displayName': a, 'abbreviation': 'AWY'}, 'score': '88'},
                  ]
                }
              ],
            }
        ]
      }));
      await r.response.close();
    });
  });
  tearDown(() => web.close(force: true));

  LiveGames make() =>
      LiveGames(Teams(), scores: Scores(base: Uri.parse('http://127.0.0.1:${web.port}/')));
  Future<List<String>> live(LiveGames g, String at, List<Programme> on) async {
    final l = [for (final x in on) (c(x.title), x)];
    await g.check(l, et(at));
    return [for (final x in g.now(l, et(at))) x.name];
  }

  const nets = 'Brooklyn Nets at New York Knicks';
  const from = 'From Madison Square Garden in New York.';

  test('a replay the guide lists like the game', () async {
    boards['basketball/nba 20261227'] = [('Brooklyn Nets', 'New York Knicks', '2026-12-27 18:00', 'in')];
    boards['basketball/nba 20261228'] = [('Cleveland Cavaliers', 'Boston Celtics', '2026-12-28 20:00', 'pre')];
    expect(await live(make(), '2026-12-27 18:05', [p(nets, '2026-12-27 18:00', 150, from)]), [nets]);
    final replay = p(nets, '2026-12-28 11:00', 180, from);
    expect(await live(make(), '2026-12-28 12:00', [replay]), isEmpty);
    // Before tonight's rematch, too; but the game itself is on again.
    boards['basketball/nba 20261228']!.add(('Brooklyn Nets', 'New York Knicks', '2026-12-28 19:00', 'pre'));
    expect(await live(make(), '2026-12-28 12:00', [replay]), isEmpty);
    expect(await live(make(), '2026-12-28 18:45', [p(nets, '2026-12-28 18:30', 180, from)]), [nets]);
    expect(await live(make(), '2026-12-28 17:35', [p(nets, '2026-12-28 17:35', 180, from)]), isEmpty);
  });

  test('games at odd hours count when they are played, and stop when they end', () async {
    final game = p('Los Angeles Lakers at Denver Nuggets', '2026-12-27 23:30', 120);
    boards['basketball/nba 20261227'] = [('Los Angeles Lakers', 'Denver Nuggets', '2026-12-27 23:30', 'in')];
    boards['basketball/nba 20261228'] = [];
    expect(await live(make(), '2026-12-28 01:00', [game]), hasLength(1)); // overtime past midnight
    boards['basketball/nba 20261227'] = [('Los Angeles Lakers', 'Denver Nuggets', '2026-12-27 23:30', 'post')];
    expect(await live(make(), '2026-12-28 01:00', [game]), isEmpty);
  });

  test('colleges: the whole division, and whichever sport they play', () async {
    boards['basketball/womens-college-basketball 20261228'] = [
      ('Temple Owls', 'Princeton Tigers', '2026-12-28 13:00', 'in')
    ];
    boards['basketball/mens-college-basketball 20261228'] = [];
    final g = make();
    expect(await live(g, '2026-12-28 13:30', [p('Temple at Princeton', '2026-12-28 13:00', 120)]),
        hasLength(1));
    expect(asked, contains('basketball/mens-college-basketball 20261228 g50'));
    expect(asked, contains('basketball/womens-college-basketball 20261228 g50'));
  });

  test('cup games of football clubs', () async {
    boards['soccer/all 20261228'] = [('Arsenal', 'Chelsea', '2026-12-28 15:00', 'in')];
    expect(await live(make(), '2026-12-28 15:30', [p('Arsenal vs. Chelsea', '2026-12-28 15:00', 120)]),
        hasLength(1));
  });

  test('asks once a minute, only for what is on; without an answer the guide decides', () async {
    final g = make();
    final game = p(nets, '2026-12-28 19:00', 180, from);
    await live(g, '2026-12-28 19:10', [p('SportsCenter', '2026-12-28 19:00', 60)]);
    expect(asked, isEmpty);
    status = 403;
    expect(await live(g, '2026-12-28 19:10', [game]), [nets]);
    await live(g, '2026-12-28 19:10', [game]);
    expect(asked, ['basketball/nba 20261228']);
    status = 200;
    boards['basketball/nba 20261228'] = [('Brooklyn Nets', 'New York Knicks', '2026-12-28 19:00', 'in')];
    expect(await live(g, '2026-12-28 19:12', [game]), [nets]);
    // It keeps an answer for a while, then goes back to the guide.
    boards['basketball/nba 20261228'] = [];
    status = 500;
    expect(await live(g, '2026-12-28 19:14', [game]), [nets]);
    expect(await live(g, '2026-12-28 19:40', [game]), [nets]);
  });

  test('scores: in the listing’s order, and new ones without looking for games again', () async {
    boards['basketball/nba 20261228'] = [('Brooklyn Nets', 'New York Knicks', '2026-12-28 19:00', 'in')];
    final g = make(), at = et('2026-12-28 21:00');
    final on = [(c('a'), p(nets, '2026-12-28 19:00', 180, from))];
    await g.check(on, at);
    final s = g.now(on, at).single.score!;
    expect(s.toJson(), {
      't': [['Brooklyn Nets', 'AWY', '88'], ['New York Knicks', 'HOM', '92']],
      's': 'in', 'd': '3:21 - 4th', 'at': et('2026-12-28 19:00').millisecondsSinceEpoch, //
    });
    boards['basketball/nba 20261228'] = [('Brooklyn Nets', 'New York Knicks', '2026-12-28 19:00', 'post')];
    expect((await g.scoresNow(at.add(const Duration(seconds: 10))))[nets]!.state, 'in'); // too soon to ask
    expect((await g.scoresNow(at.add(const Duration(seconds: 30))))[nets]!.detail, 'Final');
    // Before the game there's none; nor when nobody knows.
    boards['basketball/nba 20261228'] = [('Brooklyn Nets', 'New York Knicks', '2026-12-28 21:15', 'pre')];
    final early = [(c('a'), p(nets, '2026-12-28 21:00', 180, from))], h = make();
    await h.check(early, at);
    expect(h.now(early, at).single.score!.toJson()['t'], [['Brooklyn Nets', 'AWY'], ['New York Knicks', 'HOM']]);
    final alone = LiveGames(Teams());
    expect(alone.now(early, at).single.score, isNull);
    expect(await alone.scoresNow(at), isEmpty);
  });

  test('from the guide alone: replays the next morning', () {
    final all = [for (final h in ['03', '08', '11', '14']) p(nets, '2026-12-28 $h:00', 180, from)];
    List<String> now(List<Programme> guide, Programme x) {
      final at = x.start.add(const Duration(minutes: 5));
      final g = LiveGames(Teams())..learn([guide], at);
      return [for (final x in g.now([(c('a'), x)], at)) x.name];
    }

    // The game had left the guide, or was 17 hours ago.
    expect(now(all, all[2]), isEmpty);
    expect(now(all, all[3]), isEmpty);
    final game = p(nets, '2026-12-27 18:00', 150, from);
    expect(now([game, all[2]], all[2]), isEmpty);
    expect(now([game], game), [nets]);
    // Baseball teams play again the next day.
    Programme mlb(String at) => p('New York Yankees at Boston Red Sox', at, 180);
    expect(now([mlb('2026-07-07 18:00'), mlb('2026-07-08 02:00'), mlb('2026-07-08 12:00')], mlb('2026-07-08 12:00')),
        hasLength(1));
  });
}
