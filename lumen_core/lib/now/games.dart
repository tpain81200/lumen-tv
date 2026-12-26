import 'dart:math' as math;

import '../models.dart';
import 'teams.dart';

/// A game being played now, and the listings that show it.
class LiveGame {
  final String name;
  final double rank;
  final Map<Programme, List<Channel>> listings = Map.identity();
  LiveGame(this.name, this.rank);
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

/// Finds the games being played now among everything the guide calls sports.
class LiveGames {
  final Teams teams;
  LiveGames(this.teams);

  /// When each game was first on: later showings are replays.
  final Map<String, DateTime> _first = {};
  static const _again = Duration(hours: 16);

  /// Reads a whole guide (which should go back [_again]) for first showings.
  void learn(Iterable<List<Programme>> guide, DateTime now) {
    _first.removeWhere((_, t) => now.difference(t) > _again * 2);
    final seen = <String>{};
    for (final l in guide) {
      for (final p in l) {
        if (p.start.isAfter(now)) continue;
        if (!seen.add('${p.title}|${p.description}|${p.start}|${p.end}')) continue;
        final g = gameOf(p);
        if (g != null) _note(g.$1, p.start);
      }
    }
  }

  /// What [learn] found, to hand over from the background.
  Map<String, DateTime> get firstShown => _first;
  void remember(Map<String, DateTime> first, DateTime now) {
    _first.removeWhere((_, t) => now.difference(t) > _again * 2);
    first.forEach(_note);
  }

  void _note(String key, DateTime start) {
    final f = _first[key];
    if (f == null || start.isBefore(f) || start.difference(f) > _again) _first[key] = start;
  }

  /// What [p] shows, if it looks like a game as it's played: a key that is the
  /// same on every channel, its name, and how popular it is.
  (String, String, double)? gameOf(Programme p) {
    final title = p.title.replaceAll(_realClassic, ' ');
    final minutes = p.end.difference(p.start).inMinutes;
    if (minutes < 90 || minutes > 360 || _notLive.hasMatch(title)) return null;
    if (_oldText.hasMatch(p.description)) return null;
    final at = easternTime(p.start);
    for (final m in _date.allMatches('${p.title} ${p.description}')) {
      final d = DateTime.utc(int.parse(m[3]!), _months.indexOf(m[1]!) + 1, int.parse(m[2]!));
      if (p.title.contains(m[0]!) || p.description.startsWith('From ${m[0]!}') ||
          p.description.contains('from ${m[0]!}')) {
        if (DateTime.utc(at.year, at.month, at.day).difference(d).inDays.abs() > 1) return null;
      }
    }
    for (final m in _year.allMatches(title)) {
      final y = int.parse(m[0]!);
      if (y != at.year && !(at.month <= 2 && y == at.year - 1)) return null;
    }

    bool fits(_Sport s) {
      final hour = at.hour + at.minute / 60;
      return minutes >= s.slot && s.inSeason(at.month) && hour >= s.from && hour <= s.to;
    }

    final text = '${p.title} ${p.description}';
    final big = _bigGame.hasMatch(text) ? 10.0 : 0.0;
    if (_gameTitle.hasMatch(title)) {
      final m = teams.game(p.title, p.description);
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
        final names = [m.$2.name, m.$3.name]..sort();
        return ('$id|${names.join('|')}', '${m.$2.name} at ${m.$3.name}', s.rank + big);
      }
    }
    for (final (words, s) in _events) {
      if (!words.hasMatch(title)) continue;
      return fits(s) ? (teamText(p.title), p.title, s.rank + big / 2) : null;
    }
    return null;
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

  /// The games on [now], most popular first.
  List<LiveGame> now(Iterable<(Channel, Programme)> on) {
    final found = <String, List<(Channel, Programme)>>{};
    final names = <String, (String, double)>{};
    final read = <String, (String, String, double)?>{};
    for (final (c, p) in on) {
      final g = read.putIfAbsent(
          '${p.title}|${p.description}|${p.start}|${p.end}', () => gameOf(p));
      if (g == null) continue;
      _note(g.$1, p.start);
      (found[g.$1] ??= []).add((c, p));
      names[g.$1] ??= (g.$2, g.$3);
    }
    final out = <LiveGame>[];
    found.forEach((key, l) {
      l.removeWhere((x) => x.$2.start.difference(_first[key]!) > const Duration(minutes: 75));
      if (l.isEmpty) return;
      // On many stations: a national broadcast.
      final (name, rank) = names[key]!;
      final g = LiveGame(name, rank + 2 * math.log(l.length));
      final same = <String, Programme>{};
      for (final (c, p) in l) {
        final one = same.putIfAbsent('${p.title}|${p.description}|${p.start}|${p.end}', () => p);
        (g.listings[one] ??= []).add(c);
      }
      out.add(g);
    });
    return out..sort((a, b) => b.rank.compareTo(a.rank));
  }
}
