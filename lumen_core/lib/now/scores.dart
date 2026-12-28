import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:http/http.dart' as http;

import '../log.dart';
import '../sources/net.dart' show userAgent;

/// One team in a [Score].
class Side {
  /// The full name, as in team_list.dart.
  final String name;

  /// "NYK"
  final String short;
  final String points;
  const Side(this.name, this.short, this.points);
}

/// A game on ESPN's scoreboard.
class Score {
  final Side a, b;
  final DateTime start;

  /// "pre", "in" (also at half-time or in a delay) or "post".
  final String state;

  /// Where the game is: "3:21 - 4th", "Halftime", "Final".
  final String detail;
  const Score(this.a, this.b, this.start, this.state, [this.detail = '']);

  bool isOf(String x, String y) => a.name == x && b.name == y || a.name == y && b.name == x;

  /// With [first]'s team first.
  Score from(String first) => b.name == first ? Score(b, a, start, state, detail) : this;

  /// For the app: {t: [[name, short, points], …], s: state, d: detail, at: start}.
  Map<String, dynamic> toJson() => {
        't': [
          for (final x in [a, b]) [x.name, x.short, if (state != 'pre') x.points]
        ],
        's': state,
        if (state != 'pre') 'd': detail,
        'at': start.millisecondsSinceEpoch,
      };

  /// Whether a listing from [from] is of this game, not another one of the
  /// same teams.
  bool isOn(DateTime from) =>
      from.isAfter(start.subtract(const Duration(minutes: 90))) &&
      from.isBefore(start.add(const Duration(minutes: 75)));

  /// Whether a listing from [from] shows this game as it's played at [now].
  bool shownLive(DateTime from, DateTime now) =>
      isOn(from) &&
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

  static const _fresh = Duration(seconds: 25), _usable = Duration(minutes: 10);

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
          final sides = [
            for (final t in c['competitors'] as List)
              Side('${t['team']['displayName']}', '${t['team']['abbreviation'] ?? ''}',
                  '${t['score'] ?? ''}')
          ];
          if (sides.length != 2) continue;
          final type = (c['status'] ?? e['status'])['type'];
          out.add(Score(sides[0], sides[1], DateTime.parse('${c['date'] ?? e['date']}'),
              '${type['state']}', '${type['shortDetail'] ?? ''}'));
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
        if (s.isOf(a, b)) out.add(s);
      }
    }
    return out;
  }
}
