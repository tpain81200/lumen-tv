import 'dart:convert';

import 'team_list.dart';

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
  List<Team> _teams = const [];
  List<Team> get teams => _teams;

  /// Teams by full name, and by short name (which can be several teams').
  Map<String, Team> _byName = const {};
  Map<String, Set<Team>> _byShort = const {};
  set teams(List<Team> l) {
    _teams = l;
    _byName = {for (final t in l.reversed) teamText(t.name): t};
    _byShort = {};
    for (final t in l) {
      for (final s in t.short) {
        (_byShort[teamText(s)] ??= {}).add(t);
      }
    }
  }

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

/// Which teams a listing is about. The lists come with the server
/// (team_list.dart), made from ESPN's public ones, which can't be read
/// through every VPN.
class Teams {
  /// [lists] replaces the built-in ones (for tests): league id to teams.
  Teams([Map<String, List<Team>>? lists]) {
    final l = lists ?? _builtIn;
    for (final g in leagues) {
      g.teams = l[g.id] ?? const [];
    }
  }

  static final Map<String, List<Team>> _builtIn = {
    for (final e in (jsonDecode(teamListJson) as Map<String, dynamic>).entries)
      e.key: [for (final t in e.value as List) Team.fromJson(t as Map<String, dynamic>)],
  };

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

  /// Reads one league's list as ESPN sends it (see tool/update_teams.dart).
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
    final l = g._byShort[n];
    return g._byName[n] ?? (l != null && l.length == 1 ? l.first : null);
  }

  /// The two teams playing, or null when the listing doesn't say (or it isn't
  /// clear which teams it means).
  (Team, Team)? match(String title, String description) {
    final g = game(title, description);
    return g == null ? null : (g.$2, g.$3);
  }

  /// Like [match], with the leagues it can be (a college's teams share a name).
  (List<League>, Team, Team)? game(String title, String description) {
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
      final ids = <League>[];
      for (final g in about.isEmpty ? leagues : about) {
        final a = _find(g, m[1]!), b = _find(g, m[2]!);
        if (a == null || b == null || identical(a, b)) continue;
        found.add((a, b));
        ids.add(g);
      }
      // Several leagues can agree (a college's football and basketball teams).
      if (found.isNotEmpty &&
          found.every((f) => f.$1.name == found[0].$1.name && f.$2.name == found[0].$2.name)) {
        return (ids, found[0].$1, found[0].$2);
      }
      if (found.isNotEmpty) return null;
    }
    // "NBA Basketball", with "Indiana Pacers at New York Knicks from…" below.
    if (!_sporty.hasMatch(title) || description.isEmpty) return null;
    final first = teamText(description.split(RegExp(r'(?<=[a-z)]{2})[.!?]\s')).first);
    for (final g in about.isEmpty ? leagues : about) {
      final at = <(int, Team)>[];
      g._byName.forEach((name, t) {
        final i = first.indexOf(name);
        if (i >= 0) at.add((i, t));
      });
      if (at.length != 2) continue; // more than two: a round-up, not a game
      at.sort((a, b) => a.$1.compareTo(b.$1));
      return ([g], at[0].$2, at[1].$2);
    }
    return null;
  }

  /// The logo of the league a listing is about.
  String? leagueLogo(String title) => _ufc.hasMatch(title)
      ? _leagueLogo('ufc')
      : leagues.where((g) => g.logo != null && g.words.hasMatch(title)).firstOrNull?.logo;
}
