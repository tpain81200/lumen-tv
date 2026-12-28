import '../models.dart';
import '../vod.dart';
import 'games.dart';
import 'pictures.dart' show namesOf, pictureKey;
import 'scores.dart';

/// Something on now, and the listings (one or more channels each) showing it.
class OnNowItem {
  final String name;
  final Map<Programme, List<Channel>> listings;

  /// Of a game, when it's known.
  final Score? score;
  OnNowItem(this.name, this.listings, [this.score]);
}

class OnNowRows {
  final List<OnNowItem> games, movies, shows;
  const OnNowRows(this.games, this.movies, this.shows);
}

/// Picks what Home suggests from everything on now.
class OnNow {
  static const _most = 30;

  /// Channels that play one thing around the clock aren't "on now".
  static final _nonStop = RegExp(r'24\s*[/:-]\s*7');
  static final _notFilm = RegExp(
      r'\b(?:news|live|football|basketball|baseball|hockey|soccer|golf|racing|paid program\w*)\b',
      caseSensitive: false);

  (VodLibrary, int)? _for;
  Map<VodKind, Map<String, double>> _scores = const {};

  Map<String, double> _index(VodLibrary lib, VodKind k) {
    final out = <String, double>{};
    for (final i in lib.items(k)) {
      final s = lib.score(k, i.id);
      if (s == null) continue;
      final key = pictureKey(i.title);
      if (key.isNotEmpty && s > (out[key] ?? 0)) out[key] = s;
    }
    return out;
  }

  OnNowRows pick(List<(Channel, Programme)> on, LiveGames games, VodLibrary? lib, [DateTime? at]) {
    final live = [for (final g in games.now(on, at).take(_most)) OnNowItem(g.name, g.listings, g.score)];
    if (lib == null) return OnNowRows(live, const [], const []);
    // Popularity comes later than the titles, and changes daily.
    if (_for != (lib, lib.scoresVersion)) {
      _for = (lib, lib.scoresVersion);
      _scores = {for (final k in VodKind.values) k: _index(lib, k)};
    }
    final playing = {
      for (final g in live)
        for (final p in g.listings.keys) p.title
    };
    List<OnNowItem> popular(VodKind k, int from, int to) {
      final found = <String, OnNowItem>{};
      final score = <String, double>{};
      final same = <String, Programme>{};
      for (final (c, p) in on) {
        final m = p.end.difference(p.start).inMinutes;
        if (m < from || m > to || playing.contains(p.title)) continue;
        if (_notFilm.hasMatch(p.title) || _nonStop.hasMatch(c.name)) continue;
        for (final n in namesOf(p.title)) {
          final key = pictureKey(n);
          final s = _scores[k]![key];
          if (s == null) continue;
          score[key] = s;
          final item = found[key] ??= OnNowItem(n, Map.identity());
          final one = same.putIfAbsent('$key|${p.title}|${p.description}|${p.start}|${p.end}', () => p);
          (item.listings[one] ??= []).add(c);
          break;
        }
      }
      final keys = found.keys.toList()..sort((a, b) => score[b]!.compareTo(score[a]!));
      return [for (final key in keys.take(_most)) found[key]!];
    }

    return OnNowRows(live, popular(VodKind.movie, 80, 330), popular(VodKind.series, 15, 70));
  }
}
