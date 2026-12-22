import 'dart:convert';

import 'models.dart';
import 'search.dart';
import 'sources/adult_filter.dart';

/// Movies and series ("video on demand") offered by an Xtream Codes provider.
enum VodKind { movie, series }

/// One movie or series in a list. [poster] is the provider's image address
/// (the server hands the apps an opaque token instead).
class VodItem {
  final VodKind kind;
  final String id;
  final String title;
  final String? year;
  final double? rating;
  final String? poster;
  final List<String> categoryIds;

  /// When the provider added it (seconds since 1970), for "Recently added".
  final int added;

  /// Movies: the file type (mp4, mkv…), needed to build the play address.
  final String ext;

  /// Series lists already carry these; movies get them from [MovieInfo].
  final String? plot;
  final String? genre;
  final String? backdrop;

  VodItem({
    required this.kind,
    required this.id,
    required this.title,
    this.year,
    this.rating,
    this.poster,
    this.categoryIds = const [],
    this.added = 0,
    this.ext = 'mp4',
    this.plot,
    this.genre,
    this.backdrop,
  });

  late final List<String> _tokens = searchTokens(title);
}

class MovieInfo {
  final String plot;
  final String genre;
  final String cast;
  final String director;
  final int durationSecs;
  final List<String> backdrops;
  final String? poster;
  final String? releaseDate;
  final double? rating;
  final String ext;

  const MovieInfo({
    this.plot = '',
    this.genre = '',
    this.cast = '',
    this.director = '',
    this.durationSecs = 0,
    this.backdrops = const [],
    this.poster,
    this.releaseDate,
    this.rating,
    this.ext = 'mp4',
  });
}

class Episode {
  final String id;
  final int season;
  final int number;
  final String title;
  final String plot;
  final int durationSecs;
  final String ext;
  final String? still;
  final String? airDate;

  const Episode({
    required this.id,
    required this.season,
    required this.number,
    required this.title,
    this.plot = '',
    this.durationSecs = 0,
    this.ext = 'mkv',
    this.still,
    this.airDate,
  });

  String get label => season > 0 ? 'S$season E$number' : 'Special $number';
}

class Season {
  final int number;
  final String name;
  final List<Episode> episodes;
  const Season(this.number, this.name, this.episodes);
}

class SeriesInfo {
  final String title;
  final String plot;
  final String genre;
  final String cast;
  final List<String> backdrops;
  final String? poster;
  final String? year;
  final double? rating;
  final List<Season> seasons;

  const SeriesInfo({
    this.title = '',
    this.plot = '',
    this.genre = '',
    this.cast = '',
    this.backdrops = const [],
    this.poster,
    this.year,
    this.rating,
    this.seasons = const [],
  });

  Episode? episode(String id) {
    for (final s in seasons) {
      for (final e in s.episodes) {
        if (e.id == id) return e;
      }
    }
    return null;
  }

  /// The episode after [id] (into the next season), or null at the end.
  Episode? after(String id) {
    final all = [for (final s in seasons) ...s.episodes];
    final i = all.indexWhere((e) => e.id == id);
    return i >= 0 && i + 1 < all.length ? all[i + 1] : null;
  }
}

/// Every movie and series of a provider, with their groups.
class VodLibrary {
  final List<Category> movieCategories;
  final List<Category> seriesCategories;
  final List<VodItem> movies;
  final List<VodItem> series;
  late final Map<String, VodItem> _movieById = {for (final m in movies) m.id: m};
  late final Map<String, VodItem> _seriesById = {for (final s in series) s.id: s};
  final Map<String, List<VodItem>> _byCat = {};

  VodLibrary({
    required this.movieCategories,
    required this.seriesCategories,
    required this.movies,
    required this.series,
  });

  static VodLibrary empty() =>
      VodLibrary(movieCategories: const [], seriesCategories: const [], movies: const [], series: const []);

  List<Category> categories(VodKind k) => k == VodKind.movie ? movieCategories : seriesCategories;
  List<VodItem> items(VodKind k) => k == VodKind.movie ? movies : series;
  VodItem? byId(VodKind k, String id) => k == VodKind.movie ? _movieById[id] : _seriesById[id];

  /// Newest first. [categoryId] null: everything.
  List<VodItem> list(VodKind k, String? categoryId) => _byCat.putIfAbsent('${k.name}/$categoryId', () {
        final src = items(k);
        final l = categoryId == null
            ? List.of(src)
            : [for (final i in src) if (i.categoryIds.contains(categoryId)) i];
        l.sort((a, b) => b.added.compareTo(a.added));
        return l;
      });

  /// Providers don't say what's popular. The best stand-in: this year's and
  /// last year's releases that have a poster and a decent rating, newest
  /// added first (what the provider is adding is what people want now).
  /// Rated ones only, so the bare placeholders of brand-new uploads stay out.
  List<VodItem> popular(VodKind k, {int limit = 30, DateTime? now}) {
    final year = (now ?? DateTime.now()).year;
    List<VodItem> pick(int fromYear) => [
          for (final i in list(k, null))
            if (i.poster != null &&
                (i.rating ?? 0) >= 6.0 &&
                (int.tryParse(i.year ?? '') ?? 0) >= fromYear)
              i,
        ];
    var out = pick(year - 1);
    if (out.length < limit) out = pick(year - 3);
    return out.take(limit).toList();
  }

  /// Best title matches first; ties go to the newer one.
  List<VodItem> search(VodKind k, String query, {int limit = 40}) {
    final q = searchTokens(query);
    if (q.isEmpty) return const [];
    final joined = q.join(' ');
    final hits = <(VodItem, int)>[];
    for (final i in items(k)) {
      final t = i._tokens;
      var score = matchLevel(q, t) * 20;
      if (score == 0) continue;
      final core = t.join(' ');
      if (core == joined) {
        score += 40;
      } else if (core.startsWith(joined)) {
        score += 20;
      }
      hits.add((i, score));
    }
    hits.sort((a, b) {
      final s = b.$2.compareTo(a.$2);
      if (s != 0) return s;
      return b.$1.added.compareTo(a.$1.added);
    });
    return [for (final h in hits.take(limit)) h.$1];
  }
}

// ------------------------------------------------------------------ parsing

String _s(dynamic v) => v == null ? '' : '$v'.trim();
String? _opt(dynamic v) {
  final s = _s(v);
  return s.isEmpty || s == 'null' ? null : s;
}

double? _rating(dynamic v) {
  final d = double.tryParse(_s(v));
  return d == null || d <= 0 ? null : d;
}

String? _image(dynamic v) {
  final s = _opt(v);
  if (s == null) return null;
  return s.startsWith('http://') || s.startsWith('https://') ? s : null;
}

List<String> _images(dynamic v) {
  if (v is List) return [for (final e in v) if (_image(e) != null) _image(e)!];
  final one = _image(v);
  return one == null ? const [] : [one];
}

final _yearInName = RegExp(r'\s*[\(\[](19|20)\d\d[\)\]]\s*$');
final _catPrefix = RegExp(r'^\s*(movies?|series|vod|tv\s*shows?)\s*[-|:]\s*', caseSensitive: false);

/// Mirror groups some panels add ("Server 1", "Server 2 NEW"): not genres.
final _serverCat = RegExp(r'^\s*server\s*\d+\b', caseSensitive: false);

/// "Movie-Action" → "Action".
String cleanCategoryName(String name) {
  final n = name.replaceFirst(_catPrefix, '').trim();
  return n.isEmpty ? name.trim() : n;
}

/// Runs in an isolate. Args: [kind ('movie'|'series'), categoriesJson, listJson].
(List<Category>, List<VodItem>) parseVodList(List<String> a) {
  final kind = a[0] == 'series' ? VodKind.series : VodKind.movie;
  List asList(dynamic v) => v is List ? v : const [];
  final cats = <Category>[];
  final blocked = <String>{};
  for (final c in asList(jsonDecode(a[1]))) {
    if (c is! Map) continue;
    final id = _s(c['category_id']);
    final name = _s(c['category_name']);
    if (looksAdult(name) || flaggedAdult(c['is_adult'])) {
      blocked.add(id);
      continue;
    }
    if (_serverCat.hasMatch(name)) continue; // hidden, but its items stay
    cats.add(Category(id, cleanCategoryName(name)));
  }
  final items = <VodItem>[];
  final seen = <String>{};
  for (final e in asList(jsonDecode(a[2]))) {
    if (e is! Map) continue;
    final id = _s(kind == VodKind.movie ? e['stream_id'] : e['series_id']);
    if (id.isEmpty || !seen.add(id)) continue;
    final name = _s(e['name']);
    final ids = <String>{
      _s(e['category_id']),
      for (final c in asList(e['category_ids'])) _s(c),
    }..remove('');
    if (ids.any(blocked.contains) || looksAdult(name) || flaggedAdult(e['is_adult'])) continue;
    var year = _opt(e['year']);
    if (year != null && !RegExp(r'^(19|20)\d\d$').hasMatch(year)) year = null;
    final m = RegExp(r'[\(\[]((19|20)\d\d)[\)\]]\s*$').firstMatch(name);
    year ??= m?.group(1);
    var title = _s(e['title']);
    if (title.isEmpty) title = name.replaceFirst(_yearInName, '');
    if (title.isEmpty) title = kind == VodKind.movie ? 'Movie $id' : 'Series $id';
    items.add(VodItem(
      kind: kind,
      id: id,
      title: title,
      year: year,
      rating: _rating(e['rating']),
      poster: _image(kind == VodKind.movie ? e['stream_icon'] : e['cover']),
      categoryIds: ids.toList(),
      added: int.tryParse(_s(kind == VodKind.movie ? e['added'] : e['last_modified'])) ?? 0,
      ext: _opt(e['container_extension']) ?? 'mp4',
      plot: _opt(e['plot']),
      genre: _opt(e['genre']),
      backdrop: _images(e['backdrop_path']).firstOrNull,
    ));
  }
  final used = {for (final i in items) ...i.categoryIds};
  return ([for (final c in cats) if (used.contains(c.id)) c], items);
}

MovieInfo parseMovieInfo(String json) {
  final j = jsonDecode(json);
  final info = j is Map && j['info'] is Map ? j['info'] as Map : const {};
  final data = j is Map && j['movie_data'] is Map ? j['movie_data'] as Map : const {};
  final dur = int.tryParse(_s(info['duration_secs'])) ??
      ((int.tryParse(_s(info['episode_run_time'])) ?? 0) * 60);
  return MovieInfo(
    plot: _s(info['plot']).isEmpty ? _s(info['description']) : _s(info['plot']),
    genre: _s(info['genre']),
    cast: _s(info['cast']).isEmpty ? _s(info['actors']) : _s(info['cast']),
    director: _s(info['director']) == 'null' ? '' : _s(info['director']),
    durationSecs: dur,
    backdrops: _images(info['backdrop_path']),
    poster: _image(info['cover_big']) ?? _image(info['movie_image']),
    releaseDate: _opt(info['release_date']) ?? _opt(info['releasedate']),
    rating: _rating(info['rating']),
    ext: _opt(data['container_extension']) ?? 'mp4',
  );
}

final _episodePrefix = RegExp(r'^.*?\bS\d{1,3}\s*E\d{1,4}\b\s*[-–:|]*\s*', caseSensitive: false);

SeriesInfo parseSeriesInfo(String json) {
  final j = jsonDecode(json);
  if (j is! Map) return const SeriesInfo();
  final info = j['info'] is Map ? j['info'] as Map : const {};
  final names = <int, String>{};
  for (final s in (j['seasons'] is List ? j['seasons'] as List : const [])) {
    if (s is! Map) continue;
    final n = int.tryParse(_s(s['season_number']));
    if (n != null && _s(s['name']).isNotEmpty) names[n] = _s(s['name']);
  }
  final seriesTitle = _s(info['title']).isNotEmpty
      ? _s(info['title'])
      : _s(info['name']).replaceFirst(_yearInName, '');
  final bySeason = <int, List<Episode>>{};
  final raw = j['episodes'];
  final groups = raw is Map ? raw.values : (raw is List ? raw : const []);
  for (final g in groups) {
    for (final e in (g is List ? g : const [])) {
      if (e is! Map) continue;
      final id = _s(e['id']);
      if (id.isEmpty) continue;
      final ei = e['info'] is Map ? e['info'] as Map : const {};
      final season = int.tryParse(_s(e['season'])) ?? int.tryParse(_s(ei['season'])) ?? 1;
      final number = int.tryParse(_s(e['episode_num'])) ?? 0;
      var title = _s(e['title']).replaceFirst(_episodePrefix, '').trim();
      if (title.isEmpty ||
          title.toLowerCase() == seriesTitle.toLowerCase() ||
          RegExp(r'^episode\s*\d+$', caseSensitive: false).hasMatch(title)) {
        title = 'Episode $number';
      }
      (bySeason[season] ??= []).add(Episode(
        id: id,
        season: season,
        number: number,
        title: title,
        plot: _s(ei['plot']),
        durationSecs: int.tryParse(_s(ei['duration_secs'])) ?? 0,
        ext: _opt(e['container_extension']) ?? 'mkv',
        still: _image(ei['movie_image']) ?? _image(ei['cover_big']),
        airDate: _opt(ei['release_date']) ?? _opt(ei['air_date']),
      ));
    }
  }
  // Real seasons first, specials (season 0) last.
  final order = bySeason.keys.toList()
    ..sort((a, b) => a == 0 ? 1 : (b == 0 ? -1 : a.compareTo(b)));
  return SeriesInfo(
    title: seriesTitle,
    plot: _s(info['plot']),
    genre: _s(info['genre']),
    cast: _s(info['cast']),
    backdrops: _images(info['backdrop_path']),
    poster: _image(info['cover']),
    year: _opt(info['year']) ?? _opt(info['releaseDate'])?.split('-').first,
    rating: _rating(info['rating']),
    seasons: [
      for (final n in order)
        Season(n, names[n] ?? (n == 0 ? 'Specials' : 'Season $n'),
            bySeason[n]!..sort((a, b) => a.number.compareTo(b.number))),
    ],
  );
}
