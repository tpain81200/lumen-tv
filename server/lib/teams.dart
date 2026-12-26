import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:lumen_core/sources/net.dart' show userAgent;

import 'catalog.dart' show log;

/// A team, with its logo and colour (hex, or empty).
class Team {
  final String name;

  /// Other ways listings write it: "Bears", "Chicago".
  final List<String> short;
  final String logo;
  final String color;
  const Team(this.name, this.short, this.logo, this.color);

  Map<String, dynamic> toJson() => {'n': name, 's': short, 'l': logo, 'c': color};
  static Team fromJson(Map<String, dynamic> j) =>
      Team('${j['n']}', [for (final s in j['s'] as List) '$s'], '${j['l']}', '${j['c']}');
}

class League {
  final String id;

  /// Listings that are about this league, from their title.
  final RegExp words;
  final String? logo;
  List<Team> teams = const [];
  League(this.id, String words, [this.logo])
      : words = RegExp('\\b(?:$words)\\b', caseSensitive: false);
}

String _leagueLogo(String n) => 'https://a.espncdn.com/i/teamlogos/leagues/500/$n.png';

/// Lower case, without accents or punctuation, with a space at each end so
/// whole names can be looked for.
String teamText(String s) {
  final b = StringBuffer();
  for (final c in s.toLowerCase().split('')) {
    b.write(_accents[c] ?? c);
  }
  return ' ${b.toString().replaceAll(RegExp("['’.]"), '').replaceAll(RegExp(r'[^a-z0-9&]+'), ' ').trim()} ';
}

const _accents = {
  'á': 'a', 'à': 'a', 'ä': 'a', 'â': 'a', 'ã': 'a', 'å': 'a', 'ç': 'c', 'é': 'e', 'è': 'e', //
  'ê': 'e', 'ë': 'e', 'í': 'i', 'î': 'i', 'ï': 'i', 'ñ': 'n', 'ó': 'o', 'ô': 'o', 'ö': 'o',
  'ø': 'o', 'ú': 'u', 'ü': 'u',
};

final _sides = RegExp(r'^(.+?)\s+(?:at|vs?\.?|@)\s+(.+)$', caseSensitive: false);
final _sporty = RegExp(
    r'\b(?:nfl|nba|wnba|mlb|nhl|mls|ncaa|football|basketball|soccer|hockey|baseball|'
    r'premier league|la ?liga|bundesliga|serie a|ligue 1|liga mx|champions league)\b',
    caseSensitive: false);

/// Which teams a listing is about, from ESPN's public team lists. They change
/// once a year, so they're kept in a file and fetched again every two weeks.
class Teams {
  final Uri base;
  final File cache;
  final Duration maxAge;
  DateTime? _at;
  Future<void>? _loading;

  Teams(this.cache, {Uri? base, this.maxAge = const Duration(days: 14)})
      : base = base ?? Uri.parse('https://site.api.espn.com/apis/site/v2/sports/');

  // When only one half of a name is given, the title has to say which league.
  final leagues = [
    League('football/nfl', r'nfl|pro football', _leagueLogo('nfl')),
    League('football/college-football', r'(?:college|ncaa) football'),
    League('basketball/nba', r'nba', _leagueLogo('nba')),
    League('basketball/wnba', r'wnba', _leagueLogo('wnba')),
    League('basketball/mens-college-basketball', r"(?:men'?s )?(?:college|ncaa) basketball"),
    League('basketball/womens-college-basketball', r"women'?s (?:college|ncaa) basketball"),
    League('baseball/mlb', r'mlb|major league baseball', _leagueLogo('mlb')),
    League('hockey/nhl', r'nhl', _leagueLogo('nhl')),
    League('soccer/usa.1', r'mls|major league soccer', _leagueLogo('mls')),
    League('soccer/eng.1', r'(?:english )?premier league|epl'),
    League('soccer/esp.1', r'la ?liga'),
    League('soccer/ger.1', r'bundesliga'),
    League('soccer/ita.1', r'serie a'),
    League('soccer/fra.1', r'ligue 1'),
    League('soccer/mex.1', r'liga mx'),
    League('soccer/ned.1', r'eredivisie'),
    League('soccer/uefa.champions', r'champions league'),
  ];
  static final _ufc = RegExp(r'\bufc\b', caseSensitive: false);

  /// Loads the lists if needed. Without them there are just no team pictures.
  Future<void> load() {
    final at = _at;
    if (at != null && DateTime.now().difference(at) < maxAge) return Future.value();
    return _loading ??= _load().whenComplete(() => _loading = null);
  }

  Future<void> _load() async {
    var saved = false;
    if (_at == null) {
      try {
        final j = jsonDecode(await cache.readAsString()) as Map<String, dynamic>;
        final l = j['leagues'] as Map<String, dynamic>;
        for (final g in leagues) {
          g.teams = [for (final t in l[g.id] as List? ?? const []) Team.fromJson(t as Map<String, dynamic>)];
        }
        final at = DateTime.fromMillisecondsSinceEpoch(j['at'] as int);
        saved = DateTime.now().difference(at) < maxAge;
        if (saved) _at = at;
      } catch (_) {}
    }
    if (saved) return;
    var ok = 0;
    final left = leagues.iterator;
    Future<void> work() async {
      while (left.moveNext()) {
        final g = left.current;
        try {
          final res = await http
              .get(base.resolve('${g.id}/teams?limit=1000'), headers: {'User-Agent': userAgent})
              .timeout(const Duration(seconds: 20));
          if (res.statusCode != 200) continue;
          final t = parseTeams(jsonDecode(utf8.decode(res.bodyBytes)));
          if (t.isEmpty) continue;
          g.teams = t;
          ok++;
        } catch (_) {}
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) work()]);
    log('teams: $ok of ${leagues.length} leagues loaded');
    // Any that failed are tried again in an hour.
    _at = ok == leagues.length
        ? DateTime.now()
        : DateTime.now().subtract(maxAge - const Duration(hours: 1));
    if (ok == 0) return;
    try {
      await cache.parent.create(recursive: true);
      await cache.writeAsString(jsonEncode({
        'at': _at!.millisecondsSinceEpoch,
        'leagues': {for (final g in leagues) g.id: g.teams},
      }));
    } catch (_) {}
  }

  static List<Team> parseTeams(dynamic j) {
    final out = <Team>[];
    try {
      for (final e in ((j['sports'] as List).first['leagues'] as List).first['teams'] as List) {
        final t = e['team'] as Map;
        final logos = [for (final l in t['logos'] as List? ?? const []) l as Map];
        if (logos.isEmpty) continue;
        final logo = logos.firstWhere((l) => (l['rel'] as List? ?? const []).contains('dark'),
            orElse: () => logos.first);
        final name = '${t['displayName'] ?? ''}';
        if (name.isEmpty) continue;
        final color = '${t['color'] ?? ''}'.toLowerCase();
        out.add(Team(
            name,
            {
              for (final k in ['shortDisplayName', 'name', 'location'])
                if (t[k] is String && t[k] != name && (t[k] as String).length > 1) t[k] as String
            }.toList(),
            '${logo['href']}',
            RegExp(r'^[0-9a-f]{6}$').hasMatch(color) ? color : ''));
      }
    } catch (_) {}
    return out;
  }

  /// The team a listing calls [name]. A short name has to be only one team's
  /// ("Tigers" is many colleges).
  Team? _find(League g, String name) {
    final n = teamText(name);
    for (final t in g.teams) {
      if (teamText(t.name) == n) return t;
    }
    final l = [
      for (final t in g.teams)
        if (t.short.any((s) => teamText(s) == n)) t
    ];
    return l.length == 1 ? l.first : null;
  }

  /// The two teams playing, or null when the listing doesn't say (or it isn't
  /// clear which teams it means).
  (Team, Team)? match(String title, String description) {
    // "NFL Football: Bears at Packers"
    final colon = title.lastIndexOf(': ');
    final about = [
      for (final g in leagues)
        if (g.words.hasMatch(title)) g
    ];
    final m = _sides.firstMatch((colon > 0 ? title.substring(colon + 2) : title)
        .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]|\bno\. ?\d+\b|#\d+', caseSensitive: false), ' ')
        .trim());
    if (m != null) {
      final found = <(Team, Team)>[];
      for (final g in about.isEmpty ? leagues : about) {
        final a = _find(g, m[1]!), b = _find(g, m[2]!);
        if (a == null || b == null || identical(a, b)) continue;
        found.add((a, b));
      }
      // Several leagues can agree (a college's football and basketball teams).
      if (found.isNotEmpty &&
          found.every((f) => f.$1.name == found[0].$1.name && f.$2.name == found[0].$2.name)) {
        return found[0];
      }
      if (found.isNotEmpty) return null;
    }
    // "NBA Basketball", with "Indiana Pacers at New York Knicks from…" below.
    if (!_sporty.hasMatch(title) || description.isEmpty) return null;
    final first = teamText(description.split(RegExp(r'(?<=[a-z)]{2})[.!?]\s')).first);
    for (final g in about.isEmpty ? leagues : about) {
      final at = <(int, Team)>[];
      for (final t in g.teams) {
        final i = first.indexOf(teamText(t.name));
        if (i >= 0) at.add((i, t));
      }
      if (at.length != 2) continue; // more than two: a round-up, not a game
      at.sort((a, b) => a.$1.compareTo(b.$1));
      return (at[0].$2, at[1].$2);
    }
    return null;
  }

  /// The logo of the league a listing is about.
  String? leagueLogo(String title) => _ufc.hasMatch(title)
      ? _leagueLogo('ufc')
      : leagues.where((g) => g.logo != null && g.words.hasMatch(title)).firstOrNull?.logo;
}
