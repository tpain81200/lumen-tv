import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../log.dart';
import '../vod.dart';
import 'teams.dart';
import 'tmdb.dart';

/// What to draw for a listing: a [picture], the two [teams] playing, or a
/// league's [logo]. All null: nothing was found.
class ShowPicture {
  final String? picture;

  /// [picture] is an upright poster.
  final bool poster;
  final (Team, Team)? teams;
  final String? logo;
  const ShowPicture({this.picture, this.poster = false, this.teams, this.logo});
  bool get isEmpty => picture == null && teams == null && logo == null;
}

/// Finds a picture for what's on. Guides rarely come with any, so shows and
/// films are looked up by name in the service's own on-demand titles and on
/// TMDB, and games by their teams.
class Pictures {
  final Tmdb? tmdb;
  final Teams teams;

  /// Where TMDB's answers are kept between runs, at most [keep] of them.
  final Future<String?> Function() read;
  final Future<void> Function(String) write;
  final int keep;

  /// TMDB's answers by title ('' = it has none), and when they were given.
  final Map<String, (String, DateTime)> _known = {};
  final Map<String, Future<String?>> _asking = {};
  Future<void>? _loading;
  Timer? _save;

  Pictures(
      {required this.tmdb,
      required this.teams,
      required this.read,
      required this.write,
      this.keep = 15000});

  /// Kept in [cache].
  Pictures.inFile({required Tmdb? tmdb, required Teams teams, required File cache})
      : this(
            tmdb: tmdb,
            teams: teams,
            read: cache.readAsString,
            write: (s) async {
              await cache.parent.create(recursive: true);
              await cache.writeAsString(s);
            });

  Future<void> load() => _loading ??= () async {
        try {
          final j = jsonDecode(await read() ?? '{}') as Map<String, dynamic>;
          j.forEach((k, v) => _known[k] =
              ('${(v as List)[0]}', DateTime.fromMillisecondsSinceEpoch(v[1] as int)));
        } catch (_) {}
      }();

  /// The picture for a listing called [title] that lasts [minutes] (null:
  /// not known). [lib] is the on-demand library, if it's loaded.
  Future<ShowPicture> find(String title, String description, int? minutes, VodLibrary? lib) async {
    await load();
    final game = teams.match(title, description);
    if (game != null) return ShowPicture(teams: game);
    final names = namesOf(title);
    if (names.isEmpty) return ShowPicture(logo: teams.leagueLogo(title));
    // Too short for a film, or long enough to be one.
    final kinds = minutes != null && minutes < 65
        ? [VodKind.series]
        : minutes != null && minutes >= 80
            ? [VodKind.movie, VodKind.series]
            : [VodKind.series, VodKind.movie];
    final index = lib == null ? null : await _indexOf(lib);
    for (final n in names) {
      for (final k in kinds) {
        final own = index?[k]?[pictureKey(n)];
        if (own?.$1 != null) return ShowPicture(picture: own!.$1);
        final web = await _ask(n, k);
        if (web != null) return ShowPicture(picture: web);
        // The poster of the likeliest one beats a picture of something else.
        if (own?.$2 != null) return ShowPicture(picture: own!.$2, poster: true);
      }
    }
    return ShowPicture(logo: teams.leagueLogo(title));
  }

  Future<String?> _ask(String name, VodKind kind) {
    final t = tmdb;
    if (t == null) return Future.value();
    final key = '${kind.name}/${pictureKey(name)}';
    final hit = _known[key];
    if (hit != null) {
      final age = DateTime.now().difference(hit.$2);
      if (age < Duration(days: hit.$1.isEmpty ? 7 : 60)) {
        return Future.value(hit.$1.isEmpty ? null : hit.$1);
      }
    }
    return _asking[key] ??= _limited(() async {
      final (ok, url) = await t.pictureOf(name, kind);
      if (!ok) return null; // couldn't ask: not remembered
      _known[key] = (url ?? '', DateTime.now());
      _save ??= Timer(const Duration(seconds: 20), _write);
      return url;
    }).whenComplete(() {
      _asking.remove(key); // not returned: it would wait for itself
    });
  }

  // A few questions at a time.
  int _busy = 0;
  final _waiting = <Completer<void>>[];
  Future<T> _limited<T>(Future<T> Function() f) async {
    if (_busy >= 6) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future; // the place is handed over, still counted
    } else {
      _busy++;
    }
    try {
      return await f();
    } finally {
      _waiting.isEmpty ? _busy-- : _waiting.removeAt(0).complete();
    }
  }

  Future<void> _write() async {
    _save = null;
    try {
      if (_known.length > keep * 4 ~/ 3) {
        final old = _known.keys.take(_known.length - keep).toList();
        old.forEach(_known.remove);
      }
      await write(jsonEncode({
        for (final e in _known.entries) e.key: [e.value.$1, e.value.$2.millisecondsSinceEpoch],
      }));
    } catch (e) {
      log('pictures: could not be saved (${e.runtimeType})');
    }
  }

  /// On-demand titles by name, with their wide picture and poster.
  VodLibrary? _indexed;
  Future<Map<VodKind, Map<String, (String?, String?)>>>? _index;

  Future<Map<VodKind, Map<String, (String?, String?)>>> _indexOf(VodLibrary lib) {
    if (identical(lib, _indexed)) return _index!;
    _indexed = lib;
    return _index = () async {
      final out = <VodKind, Map<String, (String?, String?)>>{};
      for (final kind in VodKind.values) {
        final m = out[kind] = {};
        final items = lib.items(kind);
        final keys = await _keysOf([for (final i in items) i.title]);
        for (final (n, i) in items.indexed) {
          if (i.poster == null && i.backdrop == null) continue;
          final k = keys[n];
          final had = m[k];
          if (had == null || had.$1 == null && i.backdrop != null) m[k] = (i.backdrop, i.poster);
        }
      }
      return out;
    }();
  }
}

/// Tens of thousands of titles: worked out in the background.
Future<List<String>> _keysOf(List<String> titles) =>
    Isolate.run(() => [for (final t in titles) pictureKey(t)]);

/// A title as compared: no case, accents, punctuation, brackets or "The".
String pictureKey(String s) => teamText(s
        .replaceAll(RegExp(r'[ᴬ-ᵡᶦⁿ⁰-⁹ˡʳˢ]+'), ' ')
        .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ')
        .replaceFirst(RegExp(r'^\s*(?:new|live)\s*:', caseSensitive: false), ' ')
        .replaceAll('&', ' and '))
    .trim()
    .replaceFirst(RegExp(r'^the (?=.)'), '');

/// Listings that say nothing about what's on; a title of the same name would
/// be a different thing.
final _vague = RegExp(
    r'^(?:(?:local |paid |morning |evening |late |breaking |world )?(?:news|programming|programs?|'
    r'weather|sports?|movies?|films?|cine|cinema|music)|infomercial|teleshopping|to be announced|'
    r'tba|off air|sign off|no (?:information|programme|program|data|event)\b.*|programa pagado|'
    r'channel no longer available|special|special programming|public affairs events|'
    r'football|basketball|baseball|hockey|soccer|golf|tennis|boxing|wrestling|racing|rugby|cricket)$');

/// The names to look a listing up by, best first: all of it, then without
/// the presenter or the episode.
List<String> namesOf(String title) {
  final t = title.trim();
  final out = <String>[];
  void add(String s, {bool part = false}) {
    final k = pictureKey(s);
    if (k.length < 2 || _vague.hasMatch(k) || out.any((o) => pictureKey(o) == k)) return;
    if (part && !k.contains(' ')) return; // one word is too little to go by
    out.add(s.trim());
  }

  add(t);
  final host = RegExp(r'\s+with\s+\p{Lu}', unicode: true, caseSensitive: true)
          .firstMatch(t.replaceAll(' With ', ' with '))
          ?.start ??
      -1;
  if (host > 0) add(t.substring(0, host), part: true);
  final colon = t.indexOf(': ');
  if (colon > 0) add(t.substring(0, colon), part: true);
  return out;
}
