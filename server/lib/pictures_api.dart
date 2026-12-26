part of 'api.dart';

/// Pictures for what's on live TV.
extension PictureRoutes on Api {
  /// {items: [[channelId, startMs], …], shows: [name, …]} ->
  /// {items: [answer, …], shows: [answer, …]}, each answer being
  /// {p: picture, tall: 1 if it's a poster}, {v: [{n, l: logo, c: colour}, {…}]} for a game,
  /// {g: league logo}, 0 (there is none) or null (still looking: ask again).
  Future<Response> _pictures(Request r) async {
    final b = await _body(r, maxBytes: 64 * 1024);
    final items = (b['items'] as List? ?? const []).take(100).toList();
    final shows = (b['shows'] as List? ?? const []).take(100).toList();
    // On-demand titles are a big download: don't wait for it here.
    final vod = services.vod;
    if (vod != null && vod.library == null) unawaited(vod.get());
    final lib = vod?.library;

    Future<Object?> find(String title, String description, int? minutes) async {
      final p = await services.pictures.find(title, description, minutes, lib);
      // Its on-demand picture may turn up yet.
      if (p.isEmpty) return vod?.loading ?? false ? null : 0;
      return _picture(p);
    }

    Future<Object?> one(dynamic i) async {
      if (i is! List || i.length != 2 || i[1] is! num) return 0;
      final ch = catalog.byId['${i[0]}'];
      if (ch == null) return 0;
      final at = (i[1] as num).toInt();
      final p = catalog
          .cachedProgrammes(ch)
          .where((p) => p.start.millisecondsSinceEpoch == at)
          .firstOrNull;
      if (p == null) return 0;
      return find(p.title, p.description, p.end.difference(p.start).inMinutes);
    }

    Future<Object?> soon(Future<Object?> f) => f
        .then<Object?>((v) => v, onError: (_) => null)
        .timeout(const Duration(seconds: 5), onTimeout: () => null);

    final a = Future.wait([for (final i in items) soon(one(i))]);
    final s = Future.wait([
      for (final n in shows)
        soon('$n'.length > 150 ? Future.value(0) : find('$n', '', null)),
    ]);
    return _json({'items': await a, 'shows': await s});
  }

  Map<String, dynamic> _picture(ShowPicture p) {
    Map<String, dynamic> team(Team t) =>
        {'n': t.name, 'l': _images.token(t.logo), if (t.color.isNotEmpty) 'c': t.color};
    final game = p.teams;
    return {
      if (p.picture != null) 'p': _images.token(p.picture!),
      if (p.poster) 'tall': 1,
      if (game != null) 'v': [team(game.$1), team(game.$2)],
      if (p.logo != null) 'g': _images.token(p.logo!),
    };
  }
}
