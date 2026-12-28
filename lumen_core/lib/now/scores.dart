import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:http/http.dart' as http;

import '../log.dart';
import '../sources/net.dart' show userAgent;

/// A game on ESPN's scoreboard.
class Score {
  /// Full team names, as in team_list.dart.
  final Set<String> teams;
  final DateTime start;

  /// "pre", "in" (also at half-time or in a delay) or "post".
  final String state;
  const Score(this.teams, this.start, this.state);

  /// Whether a listing from [from] shows this game as it's played at [now],
  /// not another game of the same teams.
  bool shownLive(DateTime from, DateTime now) =>
      from.isAfter(start.subtract(const Duration(minutes: 90))) &&
      from.isBefore(start.add(const Duration(minutes: 75))) &&
      (state == 'in' ||
          state == 'pre' && start.difference(now) <= const Duration(minutes: 30));
}

/// Which games are being played, from the scoreboards on ESPN's website. They
/// need no key, but nobody promises them: without an answer [find] says it
/// doesn't know, and the guide has to do.
class Scores {
  /// This host also answers through VPNs, which site.api.espn.com doesn't.
  static final espn = Uri.parse('https://site.web.api.espn.com/apis/site/v2/sports/');
  final Uri base;
  Scores({Uri? base}) : base = base ?? espn;

  static const _fresh = Duration(seconds: 55), _usable = Duration(minutes: 10);

  final Map<String, (DateTime, List<Score>)> _boards = {};
  final Map<String, DateTime> _tried = {};
  final Map<String, Future<void>> _loading = {};
  bool _failing = false;

  /// The board a league's games are on: cups are only on football's big one.
  static String boardOf(String league) => league.startsWith('soccer/') ? 'soccer/all' : league;

  /// All of the first division; the plain college boards have only the top games.
  static const _groups = {
    'football/college-football': '90',
    'basketball/mens-college-basketball': '50',
    'basketball/womens-college-basketball': '50',
  };

  /// The boards' days (Eastern): also yesterday's while its games can go on.
  static List<String> _days(DateTime eastern) => [
        for (final d in [eastern, if (eastern.hour < 5) eastern.subtract(const Duration(days: 1))])
          '${d.year}${'${d.month}'.padLeft(2, '0')}${'${d.day}'.padLeft(2, '0')}'
      ];

  /// Gets the boards of [leagues] that aren't fresh. Never fails, and doesn't
  /// wait longer than [wait].
  Future<void> refresh(Iterable<String> leagues, DateTime now, DateTime eastern,
      {Duration wait = const Duration(seconds: 6)}) async {
    final boards = {for (final l in leagues) boardOf(l)};
    final days = _days(eastern);
    _boards.removeWhere((_, b) => now.difference(b.$1) > _usable);
    final all = <Future<void>>[];
    for (final b in boards) {
      for (final day in days) {
        final key = '$b $day';
        final tried = _tried[key];
        if (_loading[key] == null && tried != null && now.difference(tried) < _fresh) continue;
        all.add(_loading[key] ??= _load(key, b, day, now).whenComplete(() {
          _loading.remove(key); // in braces: returning it would wait for itself
        }));
      }
    }
    if (all.isEmpty) return;
    _tried.removeWhere((_, t) => now.difference(t) > _usable);
    await Future.wait(all).timeout(wait, onTimeout: () => const []);
  }

  Future<void> _load(String key, String board, String day, DateTime now) async {
    _tried[key] = now;
    final url = base.resolve('$board/scoreboard').replace(queryParameters: {
      'dates': day,
      'limit': '900',
      if (_groups[board] case final g?) 'groups': g,
    });
    try {
      final r = await http
          .get(url, headers: {'User-Agent': userAgent}).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw 'HTTP ${r.statusCode}';
      final body = r.bodyBytes;
      _boards[key] = (now, await _parseAway(body));
      if (_failing) log('scores: ESPN answers again');
      _failing = false;
    } catch (e) {
      if (!_failing) log('scores: no answer from ESPN (${e is String ? e : e.runtimeType}), using the guide');
      _failing = true;
    }
  }

  // In the background: a Saturday of college games is 2 MB.
  static Future<List<Score>> _parseAway(List<int> body) =>
      Isolate.run(() => parse(jsonDecode(utf8.decode(body))));

  static List<Score> parse(dynamic j) {
    final out = <Score>[];
    for (final e in (j as Map)['events'] as List) {
      try {
        for (final c in e['competitions'] as List) {
          final teams = {
            for (final t in c['competitors'] as List) '${t['team']['displayName']}'
          };
          if (teams.length != 2) continue;
          out.add(Score(teams, DateTime.parse('${c['date'] ?? e['date']}'),
              '${(c['status'] ?? e['status'])['type']['state']}'));
        }
      } catch (_) {} // one odd entry
    }
    return out;
  }

  /// The games of [a] and [b] around now in [league], or null when ESPN hasn't
  /// said (lately).
  List<Score>? find(String league, String a, String b, DateTime now, DateTime eastern) {
    final out = <Score>[];
    for (final day in _days(eastern)) {
      final got = _boards['${boardOf(league)} $day'];
      if (got == null || now.difference(got.$1) > _usable) return null;
      for (final s in got.$2) {
        if (s.teams.contains(a) && s.teams.contains(b)) out.add(s);
      }
    }
    return out;
  }
}
