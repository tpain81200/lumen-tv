import 'dart:math' as math;

import '../models.dart';
import 'scores.dart';
import 'teams.dart';

/// A game being played now, and the listings that show it.
class LiveGame {
  final String name;
  final double rank;
  final Map<Programme, List<Channel>> listings = Map.identity();

  /// Null when it isn't known.
  final Score? score;
  LiveGame(this.name, this.rank, [this.score]);
}

/// What a sport's real broadcasts look like. Sports channels fill most of the
/// day with replays that the guide lists just like the game itself, but those
/// go in shorter slots, at night, or out of season.
class _Sport {
  /// How much people want to see it.
  final double rank;

  /// The shortest slot, in minutes, and the hours it can start in (Eastern).
  final int slot;
  final double from, to;

  /// First and last month of the season.
  final int first, last;
  const _Sport(this.rank, this.slot, this.first, this.last, [this.from = 9, this.to = 23.25]);

  bool inSeason(int m) => first <= last ? m >= first && m <= last : m >= first || m <= last;
}

// European football starts between late morning and evening there.
const _sports = {
  'football/nfl': _Sport(100, 175, 8, 2),
  'football/college-football': _Sport(82, 175, 8, 1),
  'basketball/nba': _Sport(80, 140, 10, 6),
  'baseball/mlb': _Sport(74, 150, 3, 11),
  'hockey/nhl': _Sport(68, 140, 9, 6),
  'basketball/mens-college-basketball': _Sport(60, 110, 11, 4),
  'basketball/wnba': _Sport(52, 115, 5, 10),
  'basketball/womens-college-basketball': _Sport(42, 110, 11, 4),
  'soccer/uefa.champions': _Sport(72, 110, 9, 6, 11, 16.5),
  'soccer/eng.1': _Sport(70, 110, 8, 5, 6.5, 16.5),
  'soccer/mex.1': _Sport(56, 110, 1, 12, 12),
  'soccer/esp.1': _Sport(54, 110, 8, 6, 6.5, 16.5),
  'soccer/usa.1': _Sport(50, 110, 2, 12, 12),
  'soccer/ger.1': _Sport(46, 110, 8, 5, 6.5, 16.5),
  'soccer/ita.1': _Sport(46, 110, 8, 6, 6, 16.5),
  'soccer/fra.1': _Sport(38, 110, 8, 5, 6.5, 16.5),
  'soccer/ned.1': _Sport(26, 110, 8, 5, 6, 16.5),
};

/// Sports without two teams, by the listing's title.
final _events = [
  (RegExp(r'\bufc (?:fight night|\d{3})', caseSensitive: false), const _Sport(64, 110, 1, 12, 10, 24)),
  (RegExp(r'\b(?:formula (?:1|one)|f1)\b.*\bgrand prix\b', caseSensitive: false),
      const _Sport(60, 90, 3, 12, 0, 24)),
  (RegExp(r"\bnascar (?:cup|xfinity|o'reilly|craftsman|truck)", caseSensitive: false),
      const _Sport(56, 120, 2, 11, 11, 21)),
  (RegExp(r'\bindycar racing\b', caseSensitive: false), const _Sport(40, 120, 3, 9, 11, 21)),
  (RegExp(r'\b(?:wimbledon|australian open|french open|roland.garros|us open|atp|wta)\b.*\btennis\b|'
          r'\btennis\b.*\b(?:wimbledon|australian open|french open|us open)\b', caseSensitive: false),
      const _Sport(44, 110, 1, 11, 0, 24)),
  (RegExp(r'\b(?:pga tour|lpga tour|championship|masters|open|ryder cup)\b.*\bgolf\b', caseSensitive: false),
      const _Sport(36, 120, 1, 12, 7, 21)),
];

final _notLive = RegExp(
    r"\b(?:replay|re-?air|encore|classics?|condensed|highlights?|best|greatest|legends?|years|"
    r"memories|marathon|playback|shot clock|look back|rewind|vault|throwback|flashback|"
    r"pre-?game|post-?game|preview|review|recap|countdown|good morning|tonight|today|central|"
    r"gameday|this week|weekly|news|talk|insider|report|zone|360|show|documentary|under.?\d\d|u\d\d|"
    r"premier league 2|high school|g league)\b|\(r\)",
    caseSensitive: false);
final _oldText = RegExp(
    r'\b(?:replays?|encore|highlights|condensed|revisit|relive|look back|classic (?:game|match|bout)s?)\b',
    caseSensitive: false);
final _realClassic = RegExp(r'\b(?:winter|heritage|champions|bowl|world baseball) classic\b',
    caseSensitive: false);
final _gameTitle = RegExp(
    r'\b(?:at|vs?\.?|nfl|w?nba|mlb|nhl|mls|football|basketball|baloncesto|soccer|hockey|baseball|'
    r'f[uú]tbol|b[eé]isbol|la ?liga|bundesliga|premier league|champions league|liga mx|serie a|ligue 1)(?=\s|$)|@',
    caseSensitive: false);
final _date = RegExp(
    r'\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.? (\d{1,2}), (\d{4})\b');
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
final _year = RegExp(r'\b(?:19|20)\d\d\b');
final _bigGame = RegExp(
    r'\b(?:playoffs?|finals?|semi-?finals?|championship game|world series|super bowl|stanley cup final|'
    r'wild card|divisional|elimination|game (?:five|six|seven|[567]))\b',
    caseSensitive: false);
final _bowl = RegExp(r'\b(?:bowl|playoffs?|championship)\b', caseSensitive: false);
final _footballWords = RegExp(
    r'\b(?:football|stadium|bowl|quarterback|touchdowns?)\b', caseSensitive: false);
final _womens = RegExp(r"\bwomen'?s\b", caseSensitive: false);

/// US Eastern time, which the broadcast hours above are in.
DateTime easternTime(DateTime t) {
  final u = t.toUtc();
  DateTime sunday(int month, int nth, int hour) {
    final d = DateTime.utc(u.year, month);
    return DateTime.utc(u.year, month, 1 + (7 - d.weekday) % 7 + 7 * (nth - 1), hour);
  }

  final summer = !u.isBefore(sunday(3, 2, 7)) && u.isBefore(sunday(11, 1, 6));
  return u.subtract(Duration(hours: summer ? 4 : 5));
}

/// A listing that can be a game: the leagues it can be in, and its teams.
typedef _Match = (List<League>, Team, Team);

/// Finds the games being played now among everything the guide calls sports.
/// [scores] knows which are; without it, or for sports without teams, it's
/// worked out from the guide.
class LiveGames {
  final Teams teams;
  final Scores? scores;
  LiveGames(this.teams, {this.scores});

  /// When each game was first on: later showings are replays.
  final Map<String, DateTime> _first = {};

  /// How long a repeat is taken for a replay. Teams meet again the next day in
  /// baseball, and a college's men and women can play the same opponent.
  static Duration _again(String key) =>
      key.startsWith('baseball/') || key.contains('college-basketball')
          ? const Duration(hours: 16)
          : const Duration(hours: 36);
  static const _keep = Duration(hours: 72);

  /// Reads a whole guide (which should go back most of a day) for first showings.
  void learn(Iterable<List<Programme>> guide, DateTime now) {
    _first.removeWhere((_, t) => now.difference(t) > _keep);
    final seen = <String>{};
    for (final l in guide) {
      for (final p in l) {
        if (p.start.isAfter(now)) continue;
        if (!seen.add(_same(p))) continue;
        final key = gameOf(p)?.$1 ?? _replayOf(p);
        if (key != null) _note(key, p.start);
      }
    }
  }

  /// What [learn] found, to hand over from the background.
  Map<String, DateTime> get firstShown => _first;
  void remember(Map<String, DateTime> first, DateTime now) {
    _first.removeWhere((_, t) => now.difference(t) > _keep);
    first.forEach(_note);
  }

  void _note(String key, DateTime start) {
    final f = _first[key];
    if (f == null || start.isBefore(f) || start.difference(f) > _again(key)) _first[key] = start;
  }

  /// What [p] shows, if it looks like a game as it's played: a key that is the
  /// same on every channel, its name, and how popular it is.
  (String, String, double)? gameOf(Programme p) {
    if (!_canBeGame(p)) return null;
    final title = p.title.replaceAll(_realClassic, ' ');
    final minutes = p.end.difference(p.start).inMinutes;
    final at = easternTime(p.start);

    bool fits(_Sport s) {
      final hour = at.hour + at.minute / 60;
      return minutes >= s.slot && s.inSeason(at.month) && hour >= s.from && hour <= s.to;
    }

    final text = '${p.title} ${p.description}';
    final m = _teamsOf(p);
    if (m != null) {
      final id = _leagueOf(m.$1, text);
      final s = _sports[id];
      if (s == null || !fits(s)) return null;
      // No NHL games over Christmas; college football then is only bowls.
      if (id == 'hockey/nhl' && at.month == 12 && at.day >= 24 && at.day <= 26) return null;
      if (id == 'football/college-football' &&
          (at.month == 1 || at.month == 12 && at.day > 14) && !_bowl.hasMatch(text)) {
        return null;
      }
      return _named(id, m, text);
    }
    for (final (words, s) in _events) {
      if (!words.hasMatch(title)) continue;
      return fits(s) ? (teamText(p.title), p.title, s.rank + (_bigGame.hasMatch(text) ? 5 : 0)) : null;
    }
    return null;
  }

  (String, String, double) _named(String id, _Match m, String text) {
    final names = [m.$2.name, m.$3.name]..sort();
    return ('$id|${names.join('|')}', '${m.$2.name} at ${m.$3.name}',
        _sports[id]!.rank + (_bigGame.hasMatch(text) ? 10 : 0));
  }

  _Match? _teamsOf(Programme p) => _gameTitle.hasMatch(p.title.replaceAll(_realClassic, ' '))
      ? teams.game(p.title, p.description)
      : null;

  /// The game [p] shows at an hour it can't be played, so the next showing is
  /// a replay too. Not in baseball: tonight's game is often the same teams.
  String? _replayOf(Programme p) {
    if (!_canBeGame(p)) return null;
    final m = _teamsOf(p);
    if (m == null) return null;
    final text = '${p.title} ${p.description}', id = _leagueOf(m.$1, text), s = _sports[id];
    final at = easternTime(p.start), hour = at.hour + at.minute / 60;
    if (s == null || id.startsWith('baseball/') || hour >= s.from && hour <= s.to) return null;
    return _named(id, m, text).$1;
  }

  /// Whether nothing in [p] says it's a programme about sport or an old game.
  bool _canBeGame(Programme p) {
    final title = p.title.replaceAll(_realClassic, ' ');
    final minutes = p.end.difference(p.start).inMinutes;
    if (minutes < 90 || minutes > 360 || _notLive.hasMatch(title)) return false;
    if (_oldText.hasMatch(p.description)) return false;
    final at = easternTime(p.start);
    for (final m in _date.allMatches('${p.title} ${p.description}')) {
      final d = DateTime.utc(int.parse(m[3]!), _months.indexOf(m[1]!) + 1, int.parse(m[2]!));
      if (p.title.contains(m[0]!) || p.description.startsWith('From ${m[0]!}') ||
          p.description.contains('from ${m[0]!}')) {
        if (DateTime.utc(at.year, at.month, at.day).difference(d).inDays.abs() > 1) return false;
      }
    }
    for (final m in _year.allMatches(title)) {
      final y = int.parse(m[0]!);
      if (y != at.year && !(at.month <= 2 && y == at.year - 1)) return false;
    }
    return true;
  }

  /// A college plays several sports under one name.
  String _leagueOf(List<League> found, String text) {
    final ids = [for (final l in found) l.id];
    if (ids.length == 1) return ids.first;
    if (ids.contains('football/college-football') && _footballWords.hasMatch(text)) {
      return 'football/college-football';
    }
    const women = 'basketball/womens-college-basketball', men = 'basketball/mens-college-basketball';
    if (ids.contains(women) && _womens.hasMatch(text)) return women;
    return ids.contains(men) ? men : ids.first;
  }

  /// The leagues [m] can be in at this time of year, the likeliest first.
  List<String> _leaguesOf(_Match m, String text, DateTime at) => {
        _leagueOf(m.$1, text),
        for (final l in m.$1) l.id
      }.where((id) => _sports[id]?.inSeason(easternTime(at).month) ?? false).toList();

  static String _same(Programme p) => '${p.title}|${p.description}|${p.start}|${p.end}';

  /// Asks for the scores that [now] needs for what's [on].
  Future<void> check(Iterable<(Channel, Programme)> on, DateTime at) async {
    final s = scores;
    if (s == null) return;
    final seen = <String>{}, leagues = <String>{};
    for (final (_, p) in on) {
      if (!seen.add(_same(p)) || !_canBeGame(p)) continue;
      if (_teamsOf(p) case final m?) {
        leagues.addAll(_leaguesOf(m, '${p.title} ${p.description}', at));
      }
    }
    if (leagues.isNotEmpty) await s.refresh(leagues, at, easternTime(at));
  }

  /// What the scores say about [p]: the game if it's being played, null if it
  /// isn't; the bool is false when they don't know.
  (bool, (String, String, double)?) _checked(Programme p, DateTime at) {
    final s = scores;
    if (s == null || !_canBeGame(p)) return (false, null);
    final m = _teamsOf(p);
    if (m == null) return (false, null);
    final text = '${p.title} ${p.description}';
    var known = true;
    for (final id in _leaguesOf(m, text, at)) {
      final games = s.find(id, m.$2.name, m.$3.name, at, easternTime(at));
      if (games == null) {
        known = false;
      } else if (games.any((g) => g.shownLive(p.start, at))) {
        return (true, _named(id, m, text));
      }
    }
    return (known, null);
  }

  /// The games [now] found last, by name: the leagues each can be in, its
  /// teams and when its listing started.
  Map<String, (List<String>, String, String, DateTime)> _following = {};

  Score? _scoreOf(String name, DateTime at) {
    final f = _following[name];
    if (f == null) return null;
    for (final id in f.$1) {
      for (final g in scores?.find(id, f.$2, f.$3, at, easternTime(at)) ?? const <Score>[]) {
        if (g.isOn(f.$4)) return g.from(f.$2);
      }
    }
    return null;
  }

  /// The latest scores of the games [now] found last, by name.
  Future<Map<String, Score>> scoresNow(DateTime at) async {
    final leagues = {for (final f in _following.values) ...f.$1};
    if (leagues.isNotEmpty) await scores?.refresh(leagues, at, easternTime(at));
    return {
      for (final name in _following.keys)
        if (_scoreOf(name, at) case final s?) name: s
    };
  }

  /// The games on [now], most popular first.
  List<LiveGame> now(Iterable<(Channel, Programme)> on, [DateTime? at]) {
    final time = at ?? DateTime.now();
    final found = <String, List<(Channel, Programme)>>{};
    final names = <String, (String, double)>{};
    final read = <String, ((String, String, double)?, bool)>{};
    final sure = <String>{};
    final following = <String, (List<String>, String, String, DateTime)>{};
    for (final (c, p) in on) {
      final (g, played) = read.putIfAbsent(_same(p), () {
        final (known, checked) = _checked(p, time);
        final game = known ? checked : gameOf(p);
        if (game != null && !following.containsKey(game.$2)) {
          if (_teamsOf(p) case final m?) {
            following[game.$2] = (
              _leaguesOf(m, '${p.title} ${p.description}', time), //
              m.$2.name, m.$3.name, p.start
            );
          }
        }
        return (game, known && game != null);
      });
      if (g == null) continue;
      if (played) sure.add(_same(p));
      _note(g.$1, p.start);
      (found[g.$1] ??= []).add((c, p));
      names[g.$1] ??= (g.$2, g.$3);
    }
    _following = following;
    final out = <LiveGame>[];
    found.forEach((key, l) {
      l.removeWhere((x) =>
          !sure.contains(_same(x.$2)) &&
          x.$2.start.difference(_first[key]!) > const Duration(minutes: 75));
      if (l.isEmpty) return;
      // On many stations: a national broadcast.
      final (name, rank) = names[key]!;
      final g = LiveGame(name, rank + 2 * math.log(l.length), _scoreOf(name, time));
      final same = <String, Programme>{};
      for (final (c, p) in l) {
        final one = same.putIfAbsent(_same(p), () => p);
        (g.listings[one] ??= []).add(c);
      }
      out.add(g);
    });
    return out..sort((a, b) => b.rank.compareTo(a.rank));
  }
}
