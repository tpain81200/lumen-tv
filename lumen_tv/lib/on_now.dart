import 'package:lumen_core/now/pictures.dart' show pictureKey;

import 'models.dart';
import 'my_tv.dart';

/// A game's score for its card.
class GameScore {
  /// Name, short name ("NYK") and points (empty before the game) of each team.
  final List<(String, String, String)> sides;

  /// "pre", "in" or "post".
  final String state;

  /// "3:21 · 4th", "Halftime", "Final".
  final String detail;
  final DateTime start;
  const GameScore(this.sides, this.state, this.detail, this.start);

  static GameScore? parse(Object? j) {
    try {
      final m = j as Map;
      final sides = [
        for (final t in m['t'] as List)
          ('${t[0]}', '${t[1]}', (t as List).length > 2 ? '${t[2]}' : '')
      ];
      if (sides.length != 2) return null;
      return GameScore(sides, '${m['s']}', '${m['d'] ?? ''}'.replaceAll(' - ', ' · '),
          DateTime.fromMillisecondsSinceEpoch(m['at'] as int));
    } catch (_) {
      return null;
    }
  }

  /// In the order of the teams in the picture.
  List<(String, String, String)> inOrder(Iterable<String> names) =>
      names.firstOrNull == sides[1].$1 ? [sides[1], sides[0]] : sides;
}

/// One card in Home's rows of what's on: a game, film or show, on the channel
/// that suits the viewer best.
class OnNowCard {
  final String name;
  final Airing airing;

  /// Every channel showing it.
  final Set<String> channelIds;

  /// A game's, when it's known.
  final GameScore? score;
  const OnNowCard(this.name, this.airing, this.channelIds, [this.score]);
  OnNowCard scored(GameScore? s) => OnNowCard(name, airing, channelIds, s);
  Channel get channel => airing.channel;
}

/// Home's rows from the server, most popular first.
class OnNow {
  final List<OnNowCard> games, movies, shows;

  /// The server is still finding out about films and shows.
  final bool more;
  const OnNow({this.games = const [], this.movies = const [], this.shows = const [], this.more = false});

  /// The same cards with new scores.
  OnNow scored(Map<String, GameScore> s) => OnNow(
      games: [for (final g in games) g.scored(s[g.name])], movies: movies, shows: shows, more: more);

  /// [rank] is how likely the viewer wants a channel (higher is better).
  static OnNow parse(Map<String, dynamic> j, Map<String, Channel> byId, int Function(Channel) rank) {
    final used = <String>{};
    List<OnNowCard> row(String key) {
      final out = <OnNowCard>[];
      for (final i in j[key] as List? ?? const []) {
        Airing? best;
        var top = 0;
        for (final l in i['l'] as List) {
          final p = Programme(
            title: '${l['t']}',
            description: '${l['d']}',
            start: DateTime.fromMillisecondsSinceEpoch(l['s'] as int),
            end: DateTime.fromMillisecondsSinceEpoch(l['e'] as int),
          );
          for (final id in l['c'] as List) {
            final c = byId['$id'];
            if (c == null || used.contains(c.id)) continue;
            final r = rank(c) * 10 + channelNicety(c.name);
            if (best == null || r > top) {
              best = Airing(c, p);
              top = r;
            }
          }
        }
        if (best == null) continue;
        used.add(best.channel.id);
        out.add(OnNowCard('${i['n']}', best, {
          for (final l in i['l'] as List)
            for (final id in l['c'] as List) '$id'
        }, GameScore.parse(i['sc'])));
      }
      return out;
    }

    return OnNow(
        games: row('games'), movies: row('movies'), shows: row('shows'), more: j['more'] == 1);
  }
}

final _station = RegExp(r'\b[WK][A-Z]{2,3}\b|\b\d{1,2}\b');
final _spare = RegExp(r'\b(?:backup|alt|sd|lhd)\b', caseSensitive: false);
final _sharp = RegExp(r'\b(?:u?hd|4k|fhd)\b', caseSensitive: false);

/// Between channels showing the same thing: the network itself before one of
/// its local stations, and the sharper picture. 0 to 9.
int channelNicety(String name) =>
    (_station.hasMatch(name) ? 0 : 4) + (_spare.hasMatch(name) ? 0 : 3) + (_sharp.hasMatch(name) ? 2 : 0);

/// Titles that many different programmes have.
final _anyTitle = RegExp(
    r'\b(?:news|football|basketball|baseball|hockey|soccer|golf|tennis|boxing|racing|sports?|'
    r'movies?|cin[eé]|special|program(?:ming|me)?s?|infomercial|announced)$',
    caseSensitive: false);
final Map<String, String> _keys = {};

String _titleKey(String t) {
  if (_keys.length > 5000) _keys.clear();
  return _keys[t] ??= pictureKey(t);
}

/// Keeps a show from having a card in more than one place on Home, whichever
/// channel each would be on. What's added first gets the card.
class OnceEach {
  final Set<String> _shows = {};
  final Set<String> _channels = {};

  static List<String> _of(Channel c, Programme? p, String? name) {
    if (p == null) return const [];
    final key = _titleKey(p.title);
    return [
      // "College Football" on two channels can be two games.
      if (key.isEmpty || _anyTitle.hasMatch(key))
        p.description.isEmpty ? '${c.id}|$key' : '$key|${p.description}'
      else
        key,
      if (name != null) _titleKey(name),
    ];
  }

  bool _add(Iterable<String> channels, List<String> shows) {
    if (channels.any(_channels.contains) || shows.any(_shows.contains)) return false;
    _channels.addAll(channels);
    _shows.addAll(shows);
    return true;
  }

  /// Whether [c] showing [p] is new here; if so, it's now taken.
  bool channel(Channel c, Programme? p) => _add([c.id], _of(c, p, null));

  bool card(OnNowCard c) =>
      _add(c.channelIds, _of(c.channel, c.airing.programme, c.name));

  /// Takes [c] whether or not it's new.
  void keep(Channel c, Programme? p) {
    _channels.add(c.id);
    _shows.addAll(_of(c, p, null));
  }
}
