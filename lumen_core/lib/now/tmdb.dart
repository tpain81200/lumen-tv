import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../log.dart';
import '../sources/net.dart' show userAgent;
import '../vod.dart';
import 'pictures.dart' show pictureKey;

/// What's popular, from The Movie Database (themoviedb.org): its popular,
/// trending and most-rated movies and series, fetched once a day. Providers don't say how many people rated a title; TMDB does.
///
/// Needs a free TMDB key (the server's LUMEN_TMDB_KEY, or the app's setting), either the v3 "API key" or the
/// v4 "API read access token". The key never appears in logs or errors.
class Tmdb {
  final String key;
  final Uri base;
  final Duration maxAge;

  final Map<VodKind, List<TmdbTitle>> _titles = {};
  DateTime? loadedAt;
  Future<bool>? _loading;

  Tmdb(this.key, {Uri? base, this.maxAge = const Duration(hours: 24)})
      : base = base ?? Uri.parse('https://api.themoviedb.org/3/');

  /// Whether TMDB takes the key: null if so, or what's wrong.
  Future<String?> check() async {
    try {
      await _get('configuration', const {});
      return null;
    } on _TmdbError catch (e) {
      return e.status == 401 ? "TMDB doesn't know that key." : 'TMDB answered HTTP ${e.status}.';
    } catch (e) {
      final s = describeTmdbError(e);
      return '${s[0].toUpperCase()}${s.substring(1)}.';
    }
  }

  /// The lists, to keep between runs of the app.
  Map<String, dynamic> save() => {
        'at': loadedAt?.millisecondsSinceEpoch,
        for (final k in VodKind.values)
          k.name: [
            for (final t in titles(k))
              [t.title, t.original, t.year, t.popularity, t.votes, t.rating]
          ],
      };

  void restore(Map<String, dynamic> j) {
    final out = <VodKind, List<TmdbTitle>>{
      for (final k in VodKind.values)
        k: [
          for (final t in j[k.name] as List)
            TmdbTitle(
              title: t[0] as String,
              original: t[1] as String,
              year: t[2] as int?,
              popularity: (t[3] as num).toDouble(),
              votes: t[4] as int,
              rating: (t[5] as num).toDouble(),
            )
        ],
    };
    loadedAt = DateTime.fromMillisecondsSinceEpoch(j['at'] as int);
    _titles.addAll(out);
  }

  List<TmdbTitle> titles(VodKind k) => _titles[k] ?? const [];

  bool get stale => loadedAt == null || DateTime.now().difference(loadedAt!) > maxAge;

  /// A read access token is a long JWT ("eyJ..."); an API key is 32 hex digits.
  bool get _isToken => key.startsWith('eyJ');

  Future<Map<String, dynamic>> _get(String path, Map<String, String> q) async {
    final uri = base.resolve(path).replace(queryParameters: {
      ...q,
      'language': 'en-US',
      if (!_isToken) 'api_key': key,
    });
    final res = await http.get(uri, headers: {
      'User-Agent': userAgent,
      'Accept': 'application/json',
      if (_isToken) 'Authorization': 'Bearer $key',
    }).timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) throw _TmdbError(res.statusCode);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// A wide picture of the series or film called [name]. Returns whether TMDB
  /// could be asked, and the picture's address if it has one.
  Future<(bool, String?)> pictureOf(String name, VodKind kind) async {
    try {
      final j = await _get('search/${kind == VodKind.movie ? 'movie' : 'tv'}',
          {'query': name, 'include_adult': 'false'});
      final want = pictureKey(name);
      for (final r in (j['results'] as List? ?? const [])) {
        if (r is! Map || r['backdrop_path'] is! String) continue;
        final names = [r['title'], r['name'], r['original_title'], r['original_name']];
        if (names.any((n) => n is String && pictureKey(n) == want)) {
          return (true, 'https://image.tmdb.org/t/p/w780${r['backdrop_path']}');
        }
      }
      return (true, null);
    } catch (_) {
      return (false, null);
    }
  }

  /// Loads the lists (a few hundred titles of each kind). Returns whether it
  /// worked; a failure keeps the previous day's lists.
  Future<bool> refresh() => _loading ??= () async {
        try {
          final out = <VodKind, List<TmdbTitle>>{};
          for (final kind in VodKind.values) {
            final t = kind == VodKind.movie ? 'movie' : 'tv';
            final byId = <int, TmdbTitle>{};
            Future<void> pages(String path, int n, [Map<String, String> q = const {}]) async {
              for (var p = 1; p <= n; p++) {
                final j = await _get(path, {...q, 'page': '$p'});
                for (final r in (j['results'] as List? ?? const [])) {
                  if (r is! Map) continue;
                  final id = (r['id'] as num?)?.toInt();
                  if (id == null) continue;
                  final date = '${r['release_date'] ?? r['first_air_date'] ?? ''}';
                  byId[id] = TmdbTitle(
                    title: '${r['title'] ?? r['name'] ?? ''}',
                    original: '${r['original_title'] ?? r['original_name'] ?? ''}',
                    year: int.tryParse(date.length >= 4 ? date.substring(0, 4) : ''),
                    popularity: (r['popularity'] as num?)?.toDouble() ?? 0,
                    votes: (r['vote_count'] as num?)?.toInt() ?? 0,
                    rating: (r['vote_average'] as num?)?.toDouble() ?? 0,
                  );
                }
                final total = (j['total_pages'] as num?)?.toInt() ?? 1;
                if (p >= total) break;
              }
            }

            await pages('$t/popular', 15);
            await pages('trending/$t/week', 5);
            // The most-rated of all time, so classics rank in their genres too.
            await pages(
                'discover/$t', 25, {'sort_by': 'vote_count.desc', 'include_adult': 'false'});
            out[kind] = byId.values.toList();
          }
          _titles
            ..clear()
            ..addAll(out);
          loadedAt = DateTime.now();
          log('tmdb: ${titles(VodKind.movie).length} movies, ${titles(VodKind.series).length} series');
          return true;
        } on _TmdbError catch (e) {
          log('tmdb failed: TMDB answered HTTP ${e.status}${e.status == 401 ? ' (check LUMEN_TMDB_KEY)' : ''}');
          return false;
        } catch (e) {
          log('tmdb failed: ${describeTmdbError(e)}');
          return false;
        } finally {
          _loading = null;
        }
      }();
}

class _TmdbError implements Exception {
  final int status;
  _TmdbError(this.status);
}

/// Errors from the HTTP client can quote the request address, which holds
/// the key: never show more than the kind of failure.
String describeTmdbError(Object e) {
  if (e is TimeoutException) return 'TMDB took too long to answer';
  final s = '$e';
  if (s.contains('SocketException') || s.contains('ClientException')) return 'could not reach TMDB';
  return e.runtimeType.toString();
}
