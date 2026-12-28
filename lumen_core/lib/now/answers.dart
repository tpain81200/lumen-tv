import 'dart:async';

import '../models.dart';
import '../vod.dart';
import 'games.dart';
import 'on_now.dart';
import 'pictures.dart';
import 'teams.dart';

// What the app asks about what's on, answered the same way by the server and,
// without one, by the app itself.

/// {items: [[channelId, startMs], …], shows: [name, …]} ->
/// {items: [answer, …], shows: [answer, …]}, each answer being
/// {p: picture, tall: 1 if it's a poster}, {v: [{n, l: logo, c: colour}, {…}]} for a game,
/// {g: league logo}, 0 (there is none) or null (still looking: ask again).
/// [url] makes an image address into what the app is given.
Future<Map<String, dynamic>> answerPictures(
  Map<String, dynamic> body, {
  required Pictures pictures,
  required List<Programme> Function(String channelId) programmes,
  required VodLibrary? library,
  required bool libraryLoading,
  required String Function(String) url,
}) async {
  final items = (body['items'] as List? ?? const []).take(100).toList();
  final shows = (body['shows'] as List? ?? const []).take(100).toList();

  Future<Object?> find(String title, String description, int? minutes) async {
    final p = await pictures.find(title, description, minutes, library);
    // Its on-demand picture may turn up yet.
    if (p.isEmpty) return libraryLoading ? null : 0;
    return _picture(p, url);
  }

  Future<Object?> one(dynamic i) async {
    if (i is! List || i.length != 2 || i[1] is! num) return 0;
    final at = (i[1] as num).toInt();
    final p = programmes('${i[0]}')
        .where((p) => p.start.millisecondsSinceEpoch == at)
        .firstOrNull;
    if (p == null) return 0;
    return find(p.title, p.description, p.end.difference(p.start).inMinutes);
  }

  Future<Object?> soon(Future<Object?> f) => f
      .then<Object?>((v) => v, onError: (_) => null)
      .timeout(const Duration(seconds: 5), onTimeout: () => null);

  final a = Future.wait([for (final i in items) soon(one(i))]);
  final s = Future.wait([
    for (final n in shows)
      soon('$n'.length > 150 ? Future.value(0) : find('$n', '', null)),
  ]);
  return {'items': await a, 'shows': await s};
}

Map<String, dynamic> _picture(ShowPicture p, String Function(String) url) {
  Map<String, dynamic> team(Team t) =>
      {'n': t.name, 'l': url(t.logo), if (t.color.isNotEmpty) 'c': t.color};
  final game = p.teams;
  return {
    if (p.picture != null) 'p': url(p.picture!),
    if (p.poster) 'tall': 1,
    if (game != null) 'v': [team(game.$1), team(game.$2)],
    if (p.logo != null) 'g': url(p.logo!),
  };
}

/// Home's rows of what's on, most popular first:
/// {games|movies|shows: [{n: name, sc: score (a game's, see Score), l: [{t, d, s, e, c: [channelId, …]}]}],
/// more: 1 while they aren't all known yet}.
Map<String, dynamic> answerOnNow(OnNowRows rows, {required bool more}) {
  List<Object> list(List<OnNowItem> l) => [
        for (final i in l)
          {
            'n': i.name,
            if (i.score != null) 'sc': i.score!.toJson(),
            'l': [
              for (final e in i.listings.entries)
                {
                  't': e.key.title,
                  'd': e.key.description,
                  's': e.key.start.millisecondsSinceEpoch,
                  'e': e.key.end.millisecondsSinceEpoch,
                  'c': [for (final c in e.value) c.id],
                }
            ],
          }
      ];
  return {
    'games': list(rows.games),
    'movies': list(rows.movies),
    'shows': list(rows.shows),
    if (more) 'more': 1,
  };
}

/// Just the scores of the games in the last [answerOnNow]: {scores: {name: score}}.
Future<Map<String, dynamic>> answerScores(LiveGames games) async => {
      'scores': {
        for (final e in (await games.scoresNow(DateTime.now())).entries) e.key: e.value.toJson()
      }
    };
