import 'dart:isolate';

import '../models.dart';
import '../sources/xmltv.dart';
import 'games.dart';
import 'teams.dart';

/// Loads a guide like [loadXmltv], and also when each game in it was first on
/// (for [LiveGames.remember]). Both in the background: a guide is big.
Future<(Map<String, List<Programme>>, Map<String, DateTime>)> loadGuideAndGames(
        String url, Set<String>? onlyIds) =>
    Isolate.run(() async {
      // The hours before are only for telling replays from games.
      final guide = await loadXmltvHere(url, onlyIds, const Duration(hours: 20));
      final now = DateTime.now();
      final games = LiveGames(Teams())..learn(guide.values, now);
      final from = now.subtract(const Duration(hours: 3));
      guide.updateAll((_, l) => [
            for (final p in l)
              if (!p.end.isBefore(from)) p
          ]);
      guide.removeWhere((_, l) => l.isEmpty);
      return (guide, games.firstShown);
    });
