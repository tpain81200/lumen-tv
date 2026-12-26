import 'dart:convert';
import 'dart:io';

import 'package:lumen_core/models.dart';
import 'package:lumen_core/vod.dart';
import 'package:lumen_server/pictures.dart';
import 'package:lumen_server/teams.dart';
import 'package:lumen_server/tmdb.dart';
import 'package:test/test.dart';

Map<String, dynamic> team(String city, String name, String color) => {
      'team': {
        'displayName': '$city $name', 'shortDisplayName': name, 'name': name, 'location': city, //
        'color': color,
        'logos': [
          {'href': 'http://x/$name.png', 'rel': ['full', 'default']},
          {'href': 'http://x/$name-dark.png', 'rel': ['full', 'dark']},
        ],
      }
    };

void main() {
  late HttpServer web;
  late Directory dir;
  final asked = <String>[];
  final leagues = {
    'football/nfl': [
      team('Chicago', 'Bears', '0b1c3a'), team('Green Bay', 'Packers', '204e32'), //
      team('Miami', 'Dolphins', '008e97'), team('Washington', 'Commanders', '5a1414'),
    ],
    'basketball/nba': [
      team('Indiana', 'Pacers', '0c2340'), team('New York', 'Knicks', '1d428a'), //
      team('Miami', 'Heat', '98002e'), team('Washington', 'Wizards', 'e31837'),
      team('Denver', 'Nuggets', '0e2240'), team('Golden State', 'Warriors', 'fdb927'),
    ],
    'football/college-football': [
      team('Clemson', 'Tigers', 'f56600'), team('Auburn', 'Tigers', '002b5c'), //
      team('Miami', 'Hurricanes', '005030'),
    ],
  };
  final tmdb = {
    'tv/Funny You Should Ask': 'Funny You Should Ask',
    'tv/Comics Unleashed': 'Comics Unleashed',
    'movie/Holiday Inn': 'Holiday Inn',
    'tv/Extra Crispy': 'Something Else',
  };

  setUp(() async {
    asked.clear();
    dir = await Directory.systemTemp.createTemp('pics');
    web = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    web.listen((r) async {
      final p = r.uri.path;
      Object body;
      if (p.startsWith('/3/search/')) {
        final q = '${p.split('/').last}/${r.uri.queryParameters['query']}';
        asked.add(q);
        body = {
          'results': [
            if (tmdb[q] != null) {'name': tmdb[q], 'backdrop_path': '/${q.hashCode}.jpg'}
          ]
        };
      } else {
        asked.add('teams');
        final l = leagues[p.substring(1).replaceFirst('/teams', '')] ?? [team('A', 'B', '')];
        body = {
          'sports': [{'leagues': [{'teams': l}]}]
        };
      }
      r.response.headers.contentType = ContentType.json;
      r.response.write(jsonEncode(body));
      await r.response.close();
    });
  });
  tearDown(() async {
    await web.close(force: true);
    await dir.delete(recursive: true);
  });

  Pictures make() => Pictures(
      tmdb: Tmdb('0123456789abcdef0123456789abcdef',
          base: Uri.parse('http://127.0.0.1:${web.port}/3/')),
      teams: Teams(File('${dir.path}/teams.json'), base: Uri.parse('http://127.0.0.1:${web.port}/')),
      cache: File('${dir.path}/pictures.json'));

  test('games: both teams, from the title or the description', () async {
    final t = make().teams;
    await t.load();
    String? m(String title, [String d = '']) {
      final g = t.match(title, d);
      return g == null ? null : '${g.$1.name} / ${g.$2.name}';
    }

    expect(m('Denver Nuggets at Golden State Warriors'), 'Denver Nuggets / Golden State Warriors');
    expect(m('Green Bay Packers vs. Chicago Bears'), 'Green Bay Packers / Chicago Bears');
    expect(m('NFL Football: Bears at Packers'), 'Chicago Bears / Green Bay Packers');
    expect(m('NBA Basketball', 'Indiana Pacers at New York Knicks from Madison Square Garden.'),
        'Indiana Pacers / New York Knicks');
    expect(
        m('College Football',
            'The Clemson Tigers host the No. 4 Miami Hurricanes at Memorial Stadium. The Tigers beat…'),
        'Clemson Tigers / Miami Hurricanes');
    // Which Miami and Washington? Only the league can tell.
    expect(m('Miami at Washington'), isNull);
    expect(m('NBA: Miami at Washington'), 'Miami Heat / Washington Wizards');
    expect(m('FOX 17 News at Nine'), isNull);
    expect(m('A New York Knicks Podcast: Garden Party', 'Knicks talk.'), isNull);
    expect(m('NFL Football', 'Football action from around the National Football League.'), isNull);
    expect(m('NBA Tonight', 'Indiana Pacers, New York Knicks and Miami Heat highlights.'), isNull);
    expect(t.match('Denver Nuggets at Golden State Warriors', '')!.$1.logo, 'http://x/Nuggets-dark.png');
    expect(t.leagueLogo('NFL Football'), contains('/nfl.png'));
    expect(t.leagueLogo('UFC Fight Night'), contains('/ufc.png'));
    expect(t.leagueLogo('Family Feud'), isNull);
    // Kept in a file: no second download after a restart.
    final n = asked.length;
    final again = make().teams;
    await again.load();
    expect(asked.length, n);
    expect(again.match('Denver Nuggets at Golden State Warriors', ''), isNotNull);
  });

  test('names to look up', () {
    expect(namesOf('Comics Unleashed With Byron Allen'),
        ['Comics Unleashed With Byron Allen', 'Comics Unleashed']);
    expect(namesOf('NBC Nightly News: Great Americans').last, 'NBC Nightly News');
    expect(namesOf('Boxing: Main Event'), ['Boxing: Main Event']);
    expect(namesOf('Gone With the Wind'), ['Gone With the Wind']);
    for (final v in ['News', 'Paid Programming', 'To Be Announced', 'Hockey', 'SIGN OFF']) {
      expect(namesOf(v), isEmpty, reason: v);
    }
    expect(pictureKey('The Good Wife (2009)'), pictureKey('Good Wife'));
  });

  test('on-demand first, then TMDB, then the league, and answers are remembered', () async {
    VodItem item(VodKind k, String t, {String? wide, String? poster}) =>
        VodItem(kind: k, id: t, title: t, poster: poster, backdrop: wide);
    final lib = VodLibrary(movieCategories: const <Category>[], seriesCategories: const <Category>[], movies: [
      item(VodKind.movie, 'Holiday Inn', poster: 'http://own/inn.jpg'),
      item(VodKind.movie, 'Cops', poster: 'http://own/film.jpg'),
      item(VodKind.movie, 'Rare Film', poster: 'http://own/rare.jpg'),
    ], series: [
      item(VodKind.series, 'COPS (1989)', wide: 'http://own/cops.jpg', poster: 'http://own/p.jpg'),
    ]);
    final p = make();
    Future<ShowPicture> f(String t, [int? min]) => p.find(t, '', min, lib);
    expect((await f('Cops', 30)).picture, 'http://own/cops.jpg');
    expect(asked.where((a) => a != 'teams'), isEmpty);
    expect((await f('Funny You Should Ask', 30)).picture, startsWith('https://image.tmdb.org/t/p/w780/'));
    expect((await f('Comics Unleashed With Byron Allen', 30)).picture, isNotNull);
    // A wide picture is better than the on-demand poster, which is better than none.
    expect((await f('Holiday Inn', 120)).picture, startsWith('https://image.tmdb.org'));
    expect((await f('Rare Film', 120)).picture, 'http://own/rare.jpg');
    expect((await f('Rare Film', 120)).poster, isTrue);
    expect((await f('Rare Film', 30)).isEmpty, isTrue); // too short to be the film
    expect((await f('Extra Crispy', 30)).isEmpty, isTrue); // TMDB's guess is another show
    expect((await f('NFL Football', 200)).logo, contains('/nfl.png'));
    expect((await f('Paid Programming', 30)).isEmpty, isTrue);
    final n = asked.length;
    await Future.wait([f('Funny You Should Ask', 30), f('Extra Crispy', 30)]);
    expect(asked.length, n);
  });
}
