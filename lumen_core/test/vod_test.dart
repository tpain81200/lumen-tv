import 'dart:convert';

import 'package:lumen_core/sources/xtream.dart';
import 'package:lumen_core/vod.dart';
import 'package:test/test.dart';

void main() {
  final cats = jsonEncode([
    {'category_id': '1', 'category_name': 'Movie-Action'},
    {'category_id': '2', 'category_name': 'Adult'},
    {'category_id': '3', 'category_name': 'Server 1'},
    {'category_id': '4', 'category_name': 'Movies-Empty'},
    {'category_id': '6', 'category_name': 'Movies-New Releases'},
  ]);
  final movies = jsonEncode([
    {
      'stream_id': 10,
      'name': 'Heat (1995)',
      'title': 'Heat',
      'year': '1995',
      'stream_icon': 'http://img.example/heat.jpg',
      'rating': 8.3,
      'added': '100',
      'category_id': '1',
      'category_ids': [1, 3, 6],
      'container_extension': 'mkv',
    },
    {
      'stream_id': 11,
      'name': 'Ronin (1998)',
      'stream_icon': '',
      'rating': '0',
      'added': '200',
      'category_id': '3',
      'container_extension': 'mp4',
    },
    {'stream_id': 12, 'name': 'Blocked', 'category_id': '2', 'added': '300'},
    {'stream_id': 10, 'name': 'Heat duplicate', 'category_id': '1'},
  ]);

  test('movie list: names, years, groups, adult and mirror groups', () {
    final (c, items) = parseVodList(['movie', cats, movies]);
    expect([for (final x in c) x.name], ['Action']); // Adult, Server 1 and New Releases hidden; empty dropped
    expect([for (final i in items) i.id], ['10', '11']);
    final heat = items.first;
    expect(heat.title, 'Heat');
    expect(heat.year, '1995');
    expect(heat.ext, 'mkv');
    expect(heat.rating, 8.3);
    final ronin = items[1];
    expect(ronin.title, 'Ronin'); // year taken off the name
    expect(ronin.year, '1998');
    expect(ronin.poster, isNull);
    expect(ronin.rating, isNull);
  });

  test('library lists newest first and searches titles', () {
    final (c, items) = parseVodList(['movie', cats, movies]);
    final lib = VodLibrary(movieCategories: c, seriesCategories: const [], movies: items, series: const []);
    expect([for (final i in lib.list(VodKind.movie, null)) i.id], ['11', '10']);
    expect([for (final i in lib.list(VodKind.movie, '1')) i.id], ['10']);
    // In a group, titles with a poster come first, then the rest, newest first.
    final g = VodLibrary(movieCategories: const [], seriesCategories: const [], series: const [], movies: [
      VodItem(kind: VodKind.movie, id: 'old', title: 'Old', poster: 'http://x/o.jpg', categoryIds: const ['g'], added: 1),
      VodItem(kind: VodKind.movie, id: 'bare', title: 'Bare', categoryIds: const ['g'], added: 9),
      VodItem(kind: VodKind.movie, id: 'new', title: 'New', poster: 'http://x/n.jpg', categoryIds: const ['g'], added: 5),
    ]);
    expect([for (final i in g.list(VodKind.movie, 'g')) i.id], ['new', 'old', 'bare']);
    expect(lib.search(VodKind.movie, 'heat').single.id, '10');
    expect(lib.search(VodKind.movie, 'ronn').single.id, '11'); // one typo
    expect(lib.search(VodKind.movie, 'zzz'), isEmpty);
  });

  test('popular: recent releases with a poster and a decent rating, newest added first', () {
    VodItem m(String id, {String? year, double? rating, bool poster = true, int added = 0}) => VodItem(
        kind: VodKind.movie,
        id: id,
        title: 'M$id',
        year: year,
        rating: rating,
        poster: poster ? 'http://x/$id.jpg' : null,
        added: added);
    final lib = VodLibrary(movieCategories: const [], seriesCategories: const [], series: const [], movies: [
      m('a', year: '2026', rating: 7, added: 5),
      m('b', year: '2026', rating: 8, added: 9, poster: false), // brand-new placeholder
      m('c', year: '2025', rating: 5.2, added: 8), // poorly rated
      m('d', year: '2025', rating: 6.8, added: 7),
      m('e', year: '2019', rating: 9, added: 10), // old
      m('f', year: '2026', added: 11), // unrated
    ]);
    final now = DateTime(2026, 12, 22);
    expect([for (final i in lib.popular(VodKind.movie, limit: 2, now: now)) i.id], ['d', 'a']);
    // Too few this year and last: reaches back three years, still no old ones.
    expect([for (final i in lib.popular(VodKind.movie, limit: 5, now: now)) i.id], ['d', 'a']);
  });

  test('TMDB: many good ratings beat a few perfect ones; trending nudges up', () {
    const few = TmdbTitle(title: 'A', votes: 12, rating: 10);
    const many = TmdbTitle(title: 'B', votes: 25000, rating: 8.1);
    const mid = TmdbTitle(title: 'C', votes: 3000, rating: 7.4);
    const midTrending = TmdbTitle(title: 'D', votes: 3000, rating: 7.4, popularity: 900);
    expect(many.score, greaterThan(mid.score));
    expect(mid.score, greaterThan(few.score));
    expect(midTrending.score, greaterThan(mid.score));
  });

  test('TMDB titles match provider titles by name and year', () {
    VodItem m(String id, String title, String? year) =>
        VodItem(kind: VodKind.movie, id: id, title: title, year: year, poster: 'http://x/$id.jpg');
    final scores = matchScores([
      m('1', 'The Lord of the Rings: The Two Towers', '2002'),
      m('2', 'Dune: Part Two', '2024'),
      m('3', 'Dune', '1984'), // the old one: not the 2021 film
      m('4', 'Amélie', null), // no year: matches the unambiguous name
      m('5', 'Heat', '1995'),
    ], const [
      TmdbTitle(title: 'The Lord of the Rings: The Two Towers', year: 2002, votes: 22000, rating: 8.4),
      TmdbTitle(title: 'Dune: Part Two', year: 2024, votes: 6000, rating: 8.2),
      TmdbTitle(title: 'Dune', year: 2021, votes: 12000, rating: 7.8),
      TmdbTitle(title: 'Amelie', original: 'Amélie', year: 2001, votes: 11000, rating: 7.9),
    ]);
    expect(scores.keys.toSet(), {'1', '2', '4'});
  });

  test('with popularity known, groups and Popular follow it', () {
    VodItem m(String id, {bool poster = true, int added = 0}) => VodItem(
        kind: VodKind.movie, id: id, title: 'M$id', poster: poster ? 'http://x/$id.jpg' : null,
        categoryIds: const ['g'], added: added, year: '2026', rating: 7);
    final lib = VodLibrary(movieCategories: const [], seriesCategories: const [], series: const [], movies: [
      m('new', added: 9),
      m('hit', added: 1),
      m('ok', added: 2),
      m('bare', poster: false, added: 8),
    ]);
    lib.setScores(VodKind.movie, {'hit': 50, 'ok': 20, 'bare': 90});
    // Known first, most popular first; then the rest as before.
    expect([for (final i in lib.list(VodKind.movie, 'g')) i.id], ['bare', 'hit', 'ok', 'new']);
    // Popular needs a poster.
    expect([for (final i in lib.popular(VodKind.movie, limit: 4)) i.id], ['hit', 'ok']);
  });

  test('series info: seasons in order, specials last, tidy episode titles', () {
    final s = parseSeriesInfo(jsonEncode({
      'info': {'name': '1883 (2021)', 'title': '1883', 'plot': 'West.', 'backdrop_path': ['http://x/b.jpg']},
      'seasons': [
        {'season_number': 0, 'name': 'Specials'},
        {'season_number': 1, 'name': 'Season 1'},
      ],
      'episodes': {
        '0': [
          {'id': '9', 'episode_num': '1', 'title': 'Behind the scenes', 'season': 0},
        ],
        '1': [
          {'id': '2', 'episode_num': '2', 'title': '1883 - S01E02 - Behind Us', 'season': 1, 'container_extension': 'mp4'},
          {'id': '1', 'episode_num': '1', 'title': '1883 - S01E01 - 1883', 'season': 1, 'info': {'duration_secs': 3540}},
        ],
      },
    }));
    expect([for (final x in s.seasons) x.number], [1, 0]);
    final eps = s.seasons.first.episodes;
    expect([for (final e in eps) e.id], ['1', '2']);
    expect(eps[0].title, 'Episode 1'); // the title was just the series name
    expect(eps[1].title, 'Behind Us');
    expect(eps[0].durationSecs, 3540);
    expect(s.after('2')!.id, '9');
    expect(s.after('9'), isNull);
    expect(s.backdrops, ['http://x/b.jpg']);
  });

  test('play addresses carry the login only inside the URL path', () {
    final x = XtreamSource(server: 'http://p.example:8080', username: 'u s', password: 'p/w');
    expect(x.vodUrl('10', 'mkv'), 'http://p.example:8080/movie/u%20s/p%2Fw/10.mkv');
    expect(x.vodUrl('5', 'mp4', series: true), 'http://p.example:8080/series/u%20s/p%2Fw/5.mp4');
    expect(x.vodUrl('5', '../x'), endsWith('/5.mp4'));
  });
}
