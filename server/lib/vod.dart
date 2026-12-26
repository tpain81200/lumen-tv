import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:lumen_core/now/tmdb.dart';
import 'package:lumen_core/sources/net.dart';
import 'package:lumen_core/sources/xtream.dart';
import 'package:lumen_core/vod.dart';

import 'catalog.dart' show log;
import 'streams.dart' show redactUrls;

/// Movies and series of one Xtream service. Loaded the first time someone
/// opens Movies or Series (it's big), then kept for [maxAge].
class VodCatalog {
  final XtreamSource source;
  final ImageStore images;
  final Duration maxAge;

  /// Popularity (optional): sorts groups and picks Popular.
  final Tmdb? tmdb;

  VodLibrary? library;
  DateTime? loadedAt;
  String? error;
  Future<void>? _loading;

  final _movies = _Lru<MovieInfo>(300);
  final _series = _Lru<SeriesInfo>(200);

  VodCatalog(this.source, this.images, {this.maxAge = const Duration(hours: 12), this.tmdb});

  bool get loading => _loading != null;

  /// The library, loading it if needed (a stale one is refreshed in the
  /// background while the old one keeps being served).
  Future<VodLibrary?> get() async {
    final at = loadedAt;
    if (library != null) {
      if (at != null && DateTime.now().difference(at) > maxAge) unawaited(refresh());
      final t = tmdb;
      if (t != null && t.stale) unawaited(t.refresh().then((ok) => ok ? rank() : null));
      return library;
    }
    await refresh();
    return library;
  }

  Future<void> refresh() => _loading ??= () async {
        try {
          final lib = await source.loadVod();
          library = lib;
          loadedAt = DateTime.now();
          error = null;
          for (final i in [...lib.movies, ...lib.series]) {
            if (i.poster != null) images.token(i.poster!);
            if (i.backdrop != null) images.token(i.backdrop!);
          }
          log('movies and series loaded: ${lib.movies.length} movies, ${lib.series.length} series');
          final t = tmdb;
          if (t != null) {
            if (t.stale) await t.refresh();
            rank();
          }
        } catch (e) {
          error = redactUrls(describeError(e), '');
          log('movies and series failed: $error');
        } finally {
          _loading = null;
        }
      }();

  /// Matches TMDB's lists to this provider's titles and sorts by them.
  void rank() {
    final lib = library, t = tmdb;
    if (lib == null || t == null) return;
    for (final kind in VodKind.values) {
      final s = matchScores(lib.items(kind), t.titles(kind));
      lib.setScores(kind, s);
      log('tmdb: ${s.length} ${kind == VodKind.movie ? 'movies' : 'series'} ranked');
    }
  }

  Future<MovieInfo> movie(String id) async {
    final hit = _movies[id];
    if (hit != null) return hit;
    final m = await source.movieInfo(id);
    for (final u in [...m.backdrops, if (m.poster != null) m.poster!]) {
      images.token(u);
    }
    return _movies[id] = m;
  }

  Future<SeriesInfo> series(String id) async {
    final hit = _series[id];
    if (hit != null) return hit;
    final s = await source.seriesInfo(id);
    for (final u in [
      ...s.backdrops,
      if (s.poster != null) s.poster!,
      for (final season in s.seasons)
        for (final e in season.episodes)
          if (e.still != null) e.still!,
    ]) {
      images.token(u);
    }
    return _series[id] = s;
  }
}

class _Lru<T> {
  final int max;
  final _m = <String, (DateTime, T)>{};
  _Lru(this.max);

  T? operator [](String k) {
    final e = _m.remove(k);
    if (e == null) return null;
    if (DateTime.now().difference(e.$1) > const Duration(hours: 6)) return null;
    _m[k] = e;
    return e.$2;
  }

  void operator []=(String k, T v) {
    _m.remove(k);
    _m[k] = (DateTime.now(), v);
    if (_m.length > max) _m.remove(_m.keys.first);
  }
}

/// Posters, backdrops and episode pictures, fetched through the VPN and
/// cached on disk. The apps only ever see an opaque token, never the
/// provider's address.
class ImageStore {
  final String dir;
  final int maxBytes;
  final _urls = <String, String>{};
  final _fetches = <String, Future<(List<int>, String)?>>{};
  final _misses = <String, DateTime>{};
  int _writes = 0;

  ImageStore(this.dir, {this.maxBytes = 400 * 1024 * 1024});

  static final tokenRe = RegExp(r'^[0-9a-f]{24}$');

  String token(String url) {
    final t = sha1.convert(utf8.encode(url)).toString().substring(0, 24);
    _urls[t] = url;
    return t;
  }

  String? tokenOrNull(String? url) => url == null ? null : token(url);

  Future<(List<int>, String)?> get(String t) async {
    if (!tokenRe.hasMatch(t)) return null;
    final file = File('$dir/$t');
    final typeFile = File('$dir/$t.type');
    if (await file.exists() && await typeFile.exists()) {
      return (await file.readAsBytes(), await typeFile.readAsString());
    }
    final url = _urls[t];
    if (url == null) return null;
    final miss = _misses[t];
    if (miss != null && DateTime.now().difference(miss) < const Duration(hours: 1)) return null;
    return _fetches[t] ??= () async {
      try {
        final res = await http.get(Uri.parse(url),
            headers: {'User-Agent': userAgent}).timeout(const Duration(seconds: 15));
        final type = res.headers['content-type'] ?? '';
        if (res.statusCode != 200 ||
            !type.startsWith('image/') ||
            res.bodyBytes.isEmpty ||
            res.bodyBytes.length > 6 * 1024 * 1024) {
          _misses[t] = DateTime.now();
          return null;
        }
        await file.parent.create(recursive: true);
        await file.writeAsBytes(res.bodyBytes);
        await typeFile.writeAsString(type);
        if (++_writes % 200 == 0) unawaited(_prune());
        return (res.bodyBytes as List<int>, type);
      } catch (_) {
        _misses[t] = DateTime.now();
        return null;
      } finally {
        _fetches.remove(t);
      }
    }();
  }

  /// Keeps the cache under [maxBytes] by deleting the least recently written.
  Future<void> _prune() async {
    try {
      final files = <(File, int, DateTime)>[];
      var total = 0;
      await for (final e in Directory(dir).list()) {
        if (e is! File || e.path.endsWith('.type')) continue;
        final st = await e.stat();
        files.add((e, st.size, st.modified));
        total += st.size;
      }
      if (total <= maxBytes) return;
      files.sort((a, b) => a.$3.compareTo(b.$3));
      for (final (f, size, _) in files) {
        if (total <= maxBytes * 0.8) break;
        try {
          await f.delete();
          await File('${f.path}.type').delete();
        } catch (_) {}
        total -= size;
      }
    } catch (_) {}
  }
}

/// Where each movie and episode was left off, shared by every device, per
/// service. Keys: m:<movie>, e:<episode>, and s:<series> → the series'
/// latest episode (what "Continue watching" shows).
class ProgressStore {
  final File file;
  final int maxEntries;
  Map<String, Map<String, dynamic>> _m = {};
  Timer? _save;

  ProgressStore(String dataDir, String serviceId, {this.maxEntries = 3000})
      : file = File('$dataDir/progress-$serviceId.json');

  static final keyRe = RegExp(r'^[mes]:[A-Za-z0-9_-]{1,40}$');

  Future<void> load() async {
    try {
      final j = jsonDecode(await file.readAsString());
      if (j is Map) {
        _m = {
          for (final e in j.entries)
            if (e.value is Map && keyRe.hasMatch('${e.key}'))
              '${e.key}': Map<String, dynamic>.from(e.value as Map),
        };
      }
    } catch (_) {}
  }

  Map<String, dynamic>? operator [](String key) => _m[key];

  Map<String, Map<String, dynamic>> get all => _m;

  /// Saves a position. Episodes also update their series' "latest".
  void record({
    required String key,
    required int pos,
    required int dur,
    String? seriesId,
    int? season,
    int? episode,
  }) {
    final t = DateTime.now().millisecondsSinceEpoch;
    _m.remove(key);
    _m[key] = {'p': pos, 'd': dur, 't': t};
    if (key.startsWith('e:') && seriesId != null) {
      _m.remove('s:$seriesId');
      _m['s:$seriesId'] = {'e': key.substring(2), 'sn': season ?? 0, 'en': episode ?? 0, 't': t};
    }
    while (_m.length > maxEntries) {
      _m.remove(_m.keys.first);
    }
    _scheduleSave();
  }

  /// "Remove from Continue watching": forgets a movie's place, or hides a
  /// series (its episodes keep their places).
  void remove(String key) {
    if (_m.remove(key) != null) _scheduleSave();
  }

  /// Most recent first: unfinished movies, and series by their latest episode.
  List<(String, Map<String, dynamic>)> continuing({int limit = 30}) {
    final out = <(String, Map<String, dynamic>)>[];
    for (final e in _m.entries.toList().reversed) {
      if (e.key.startsWith('m:')) {
        final p = (e.value['p'] as num?)?.toInt() ?? 0;
        final d = (e.value['d'] as num?)?.toInt() ?? 0;
        if (p < 30 || (d > 0 && p > d * 0.95)) continue;
        out.add((e.key, e.value));
      } else if (e.key.startsWith('s:')) {
        out.add((e.key, e.value));
      }
      if (out.length >= limit) break;
    }
    return out;
  }

  void _scheduleSave() {
    _save?.cancel();
    _save = Timer(const Duration(seconds: 2), flush);
  }

  Future<void> flush() async {
    _save?.cancel();
    _save = null;
    try {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(_m), flush: true);
      await tmp.rename(file.path);
    } catch (e) {
      log('could not save ${file.path}: $e');
    }
  }
}
