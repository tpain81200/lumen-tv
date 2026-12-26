import 'models.dart';
import 'my_tv.dart';

/// One card in Home's rows of what's on: a game, film or show, on the channel
/// that suits the viewer best.
class OnNowCard {
  final String name;
  final Airing airing;

  /// Every channel showing it.
  final Set<String> channelIds;
  const OnNowCard(this.name, this.airing, this.channelIds);
  Channel get channel => airing.channel;
}

/// Home's rows from the server, most popular first.
class OnNow {
  final List<OnNowCard> games, movies, shows;

  /// The server is still finding out about films and shows.
  final bool more;
  const OnNow({this.games = const [], this.movies = const [], this.shows = const [], this.more = false});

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
        }));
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
