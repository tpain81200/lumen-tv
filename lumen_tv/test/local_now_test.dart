import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_core/now/scores.dart';
import 'package:lumen_core/now/tmdb.dart';
import 'package:lumen_tv/app_state.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/pictures.dart';
import 'package:lumen_tv/server_api.dart';
import 'package:lumen_tv/vod/vod_data.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

String x(DateTime t) =>
    '${t.toUtc().toIso8601String().replaceAll(RegExp(r'[-:T]'), '').substring(0, 14)} +0000';

/// A provider, TMDB and a Lumen TV server in one, noting who's asked for what.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late HttpServer web;
  final asked = <String>[];
  final start = DateTime.now().subtract(const Duration(minutes: 30));
  final end = start.add(const Duration(minutes: 130));
  const good = '0123456789abcdef0123456789abcdef';

  setUp(() async {
    HttpOverrides.global = null;
    asked.clear();
    SharedPreferences.setMockInitialValues({});
    web = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    web.listen((r) async {
      final p = r.uri.path, q = r.uri.queryParameters;
      asked.add(p);
      Object body = {};
      if (p == '/xmltv.php') {
        String prog(String ch, String t) =>
            '<programme channel="$ch" start="${x(start)}" stop="${x(end)}"><title>$t</title></programme>';
        body = '<tv>${prog('a', 'Green Bay Packers at Chicago Bears')}${prog('b', 'Shrek')}'
            '${prog('c', 'Holiday Inn')}</tv>';
      } else if (p == '/player_api.php') {
        body = switch (q['action']) {
          'get_live_categories' => [{'category_id': '1', 'category_name': 'US'}],
          'get_live_streams' => [
              for (final (i, id) in ['a', 'b', 'c'].indexed)
                {'stream_id': i + 1, 'num': i + 1, 'name': 'Ch $id', 'epg_channel_id': id, 'category_id': '1'}
            ],
          'get_vod_categories' => [{'category_id': '5', 'category_name': 'Films'}],
          'get_vod_streams' => [
              {'stream_id': 9, 'name': 'Other (2001)', 'category_id': '5', 'stream_icon': 'http://x/o.jpg'},
              {'stream_id': 8, 'name': 'Shrek (2001)', 'category_id': '5', 'stream_icon': 'http://x/s.jpg'},
            ],
          'get_series_categories' || 'get_series' => [],
          _ => {'user_info': {'auth': 1, 'status': 'Active'}, 'server_info': {}},
        };
      } else if (p.startsWith('/3/')) {
        if (q['api_key'] != good) r.response.statusCode = 401;
        final film = {
          'id': 1, 'title': 'Shrek', 'release_date': '2001-05-18', 'popularity': 50, //
          'vote_count': 9000, 'vote_average': 7.7,
        };
        body = {
          'total_pages': 1,
          'results': p.contains('search/movie') && q['query'] == 'Holiday Inn'
              ? [{'title': 'Holiday Inn', 'backdrop_path': '/h.jpg'}]
              : p.endsWith('movie/popular') ? [film] : [],
        };
      } else if (p.startsWith('/espn/')) {
        body = {
          'events': [
              {
                'date': start.toUtc().toIso8601String(),
                'status': {'type': {'state': 'in'}},
                'competitions': [
                  {
                    'competitors': [
                      for (final t in ['Chicago Bears', 'Green Bay Packers']) {'team': {'displayName': t}}
                    ]
                  }
                ],
              }
          ]
        };
      } else if (p == '/api/now') {
        body = {'games': [], 'movies': [], 'shows': []};
      } else if (p == '/api/pictures') {
        body = {'items': [{'p': 'tok'}], 'shows': []};
      }
      r.response.headers.contentType = body is String ? ContentType.text : ContentType.json;
      r.response.write(body is String ? body : jsonEncode(body));
      await r.response.close();
    });
  });
  tearDown(() => web.close(force: true));

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 100 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(ok(), isTrue);
  }

  test('without a server the app finds pictures, games and films itself', () async {
    try {
      MediaKit.ensureInitialized(); // signing in stops the player
    } catch (_) {
      return markTestSkipped('needs libmpv');
    }
    final app = AppState();
    await app.init();
    final url = 'http://127.0.0.1:${web.port}';
    app.local.scores = Scores(base: Uri.parse('$url/espn/'));
    app.local.makeTmdb = (k) => Tmdb(k, base: Uri.parse('$url/3/'));
    expect(await app.signInDirect(url, 'u', 'p'), isNull);
    final byName = {for (final c in app.library!.channels) c.name: c};
    await until(() => !app.guideLoading && app.nowOn(byName['Ch a']!, DateTime.now()) != null);
    final repo = app.vod! as DirectVodRepo..load();
    await until(() => repo.loaded != null);
    Programme on(String n) => app.nowOn(byName[n]!, DateTime.now())!;
    ShowArt? artOf(String n) => app.artFor(byName[n], on(n));

    // No key: games by their teams, and what the provider has.
    for (final n in ['Ch a', 'Ch b', 'Ch c']) {
      artOf(n);
    }
    await until(() => artOf('Ch a') != null && artOf('Ch b') != null);
    expect(artOf('Ch a')!.teams.map((t) => t.name), ['Green Bay Packers', 'Chicago Bears']);
    expect(artOf('Ch a')!.teams.first.logo, startsWith('https://a.espncdn.com/'));
    expect(artOf('Ch b')!.picture, 'http://x/s.jpg');
    expect(artOf('Ch c'), isNull);
    final first = (await app.onNow())!;
    expect(first.movies, isEmpty); // nobody says what's popular
    final m = start.toUtc().month;
    if (m >= 8 || m <= 2) {
      expect(first.games.map((g) => g.name), ['Green Bay Packers at Chicago Bears']);
      expect(asked.where((a) => a.startsWith('/espn/')).toSet(), {'/espn/football/nfl/scoreboard'});
    }
    expect(asked.where((a) => a.startsWith('/3/')), isEmpty);

    // A wrong key isn't kept; a good one is.
    expect(await app.local.setTmdbKey('nonsense'), contains("doesn't look like"));
    expect(await app.local.setTmdbKey('f' * 32), "TMDB doesn't know that key.");
    expect(app.local.tmdbKey, isEmpty);
    expect(await app.local.setTmdbKey(' $good '), isNull);
    expect((await app.onNow())!.movies.map((c) => c.name), ['Shrek']);
    artOf('Ch c');
    await until(() => artOf('Ch c') != null);
    expect(artOf('Ch c')!.picture, 'https://image.tmdb.org/t/p/w780/h.jpg');

    // The lists are kept: not downloaded again the next time.
    asked.clear();
    final again = AppState();
    await again.init();
    expect(again.local.tmdb!.stale, isFalse);
    expect(again.local.tmdb!.titles(VodKind.movie).single.title, 'Shrek');
    expect(asked.where((a) => a.startsWith('/3/')), isEmpty);
    expect(asked.where((a) => a.startsWith('/api/')), isEmpty); // no server
  });

  test('with a server, the server does it', () async {
    SharedPreferences.setMockInitialValues({'directTmdbKey': good});
    final app = AppState();
    await app.init();
    expect(app.direct, isFalse);
    ServerApi.configure(Uri.parse('http://127.0.0.1:${web.port}'), 'c=1');
    asked.clear();
    app.debugSetLibrary(const Library([], [
      Channel(id: '1', number: 1, name: 'a', url: '', categoryId: '1'),
    ]));
    expect(await app.onNow(), isNotNull);
    final p = Programme(title: 'Green Bay Packers at Chicago Bears', description: '', start: start, end: end);
    app.artFor(app.channelById('1'), p);
    await until(() => app.artFor(app.channelById('1'), p) != null);
    expect(app.artFor(app.channelById('1'), p)!.picture, contains('/api/vod/img/tok'));
    expect(asked.toSet(), {'/api/now', '/api/pictures'}); // nothing else, TMDB included
  });
}
