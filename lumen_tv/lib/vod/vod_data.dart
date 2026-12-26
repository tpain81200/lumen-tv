import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:lumen_core/sources/xtream.dart';
import 'package:lumen_core/vod.dart' as core;
import 'package:shared_preferences/shared_preferences.dart';

import '../server_api.dart';
import '../sources/net.dart';

export 'package:lumen_core/vod.dart' show VodKind;

/// A movie or series as the screens show it.
class VodTitle {
  final core.VodKind kind;
  final String id;
  final String title;
  final String? year;
  final double? rating;

  /// Ready-to-load image address (through the server, or the provider's own
  /// when signed in straight to it).
  final String? poster;
  final String? genre;
  final String? plot;
  final String? backdrop;

  /// Continue watching: where it was left off, and (series) which episode.
  final int? pos;
  final int? dur;
  final String? episodeId;
  final int? season;
  final int? episode;

  const VodTitle({
    required this.kind,
    required this.id,
    required this.title,
    this.year,
    this.rating,
    this.poster,
    this.genre,
    this.plot,
    this.backdrop,
    this.pos,
    this.dur,
    this.episodeId,
    this.season,
    this.episode,
  });

  bool get isSeries => kind == core.VodKind.series;

  /// 0..1 watched, or null.
  double? get progress =>
      (pos != null && dur != null && dur! > 0) ? (pos! / dur!).clamp(0, 1) : null;

  String get progressKey => isSeries ? 's:$id' : 'm:$id';
}

class VodGroup {
  final String id;
  final String name;
  final int count;
  const VodGroup(this.id, this.name, this.count);
}

class VodHome {
  final List<VodGroup> groups;
  final List<VodTitle> continuing;
  final List<VodTitle> recent;
  final int total;

  /// Recent releases with a poster and a decent rating (see VodLibrary.popular).
  final List<VodTitle> popular;
  const VodHome(this.groups, this.continuing, this.recent, this.total, {this.popular = const []});
}

class VodEpisode {
  final String id;
  final int season;
  final int number;
  final String title;
  final String plot;
  final int duration;
  final String? still;
  final String? date;

  /// Where it was left off (seconds), and its length as last seen.
  int? pos;
  int? dur;

  VodEpisode({
    required this.id,
    required this.season,
    required this.number,
    required this.title,
    this.plot = '',
    this.duration = 0,
    this.still,
    this.date,
    this.pos,
    this.dur,
  });

  String get label => season > 0 ? 'S$season E$number' : 'Special $number';
  int get length => (dur ?? 0) > 0 ? dur! : duration;
  double? get progress => (pos != null && length > 0) ? (pos! / length).clamp(0, 1) : null;
  bool get watched => (progress ?? 0) > 0.92;
}

class VodSeason {
  final int number;
  final String name;
  final List<VodEpisode> episodes;
  const VodSeason(this.number, this.name, this.episodes);
}

/// A movie's or series' page.
class VodDetails {
  final VodTitle title;
  final String? backdrop;
  final String plot;
  final String genre;
  final String cast;
  final String director;
  final int duration;
  final String? date;

  /// Movies: where it was left off.
  int? pos;
  int? dur;

  final List<VodSeason> seasons;

  /// Series: the last episode watched.
  final String? latestEpisode;

  VodDetails({
    required this.title,
    this.backdrop,
    this.plot = '',
    this.genre = '',
    this.cast = '',
    this.director = '',
    this.duration = 0,
    this.date,
    this.pos,
    this.dur,
    this.seasons = const [],
    this.latestEpisode,
  });

  List<VodEpisode> get episodes => [for (final s in seasons) ...s.episodes];

  VodEpisode? episode(String id) => episodes.where((e) => e.id == id).firstOrNull;

  VodEpisode? after(String id) {
    final all = episodes;
    final i = all.indexWhere((e) => e.id == id);
    return i >= 0 && i + 1 < all.length ? all[i + 1] : null;
  }

  /// What "Play" should start: the episode in progress, else the one after
  /// the last finished, else the first.
  VodEpisode? get nextUp {
    final all = episodes.where((e) => e.season > 0).toList();
    if (all.isEmpty) return episodes.firstOrNull;
    final latest = latestEpisode == null ? null : episode(latestEpisode!);
    if (latest != null) return latest.watched ? (after(latest.id) ?? latest) : latest;
    return all.first;
  }
}

/// What to play.
class VodPlayRequest {
  final VodTitle title;
  final VodEpisode? episode;
  final VodDetails? details; // series: for "next episode"
  final int startAt;

  const VodPlayRequest(this.title, {this.episode, this.details, this.startAt = 0});

  String get key => episode != null ? 'e:${episode!.id}' : 'm:${title.id}';
  String get name => episode != null ? '${title.title} · ${episode!.label}' : title.title;
}

/// Where the player got its stream, and how to keep it open.
class VodStream {
  final String url;
  final Map<String, String> headers;

  /// Browsers: the converted stream starts this many seconds in.
  final int offset;
  const VodStream(this.url, {this.headers = const {}, this.offset = 0});
}

class VodBusy implements Exception {
  final String title;
  VodBusy(this.title);
  @override
  String toString() =>
      'Someone else is watching $title, and your plan allows one stream at a time.';
}

/// Movies and series, from the Lumen TV server or straight from a provider.
abstract class VodRepo {
  Future<VodHome> home(core.VodKind kind);
  Future<(int, List<VodTitle>)> list(core.VodKind kind, String? group, int offset, int limit);
  Future<(List<VodTitle>, List<VodTitle>)> search(String q);
  Future<VodDetails> details(VodTitle t);

  /// Starts a stream. [hls] (browsers): converted from [start] seconds.
  Future<VodStream> play(VodPlayRequest r,
      {required String clientId, bool hls = false, int start = 0});
  Future<void> ping(String clientId);
  Future<void> saveProgress(VodPlayRequest r, int pos, int dur);
  Future<void> forget(VodTitle t);
}

// ------------------------------------------------------------------ server

class ServerVodRepo implements VodRepo {
  static String? _img(dynamic token) =>
      token is String ? ServerApi.url('/api/vod/img/$token').toString() : null;

  static VodTitle _title(core.VodKind kind, Map j) => VodTitle(
        kind: kind,
        id: '${j['i']}',
        title: '${j['t']}',
        year: j['y'] as String?,
        rating: (j['r'] as num?)?.toDouble(),
        poster: _img(j['p']),
        genre: j['g'] as String?,
        plot: j['o'] as String?,
        backdrop: _img(j['b']),
        pos: (j['pos'] as num?)?.toInt(),
        dur: (j['dur'] as num?)?.toInt(),
        episodeId: j['ep'] is Map ? '${j['ep']['i']}' : null,
        season: j['ep'] is Map ? (j['ep']['sn'] as num?)?.toInt() : null,
        episode: j['ep'] is Map ? (j['ep']['en'] as num?)?.toInt() : null,
      );

  Future<Map<String, dynamic>> _get(String path, Map<String, String> q) async {
    final r = await http
        .get(ServerApi.url(path, q), headers: ServerApi.headers)
        .timeout(const Duration(seconds: 150));
    if (r.statusCode == 401) throw NeedsLogin();
    final j = r.body.isEmpty ? null : jsonDecode(r.body);
    if (r.statusCode != 200) {
      throw FetchException(
          j is Map && j['error'] != null ? '${j['error']}' : 'Server error ${r.statusCode}');
    }
    return j as Map<String, dynamic>;
  }

  Future<http.Response> _post(String path, Object body,
      {Duration timeout = const Duration(seconds: 20)}) async {
    final r = await http
        .post(ServerApi.url(path),
            headers: {...ServerApi.headers, 'content-type': 'application/json'},
            body: jsonEncode(body))
        .timeout(timeout);
    if (r.statusCode == 401) throw NeedsLogin();
    return r;
  }

  @override
  Future<VodHome> home(core.VodKind kind) async {
    final j = await _get('/api/vod/home', {'kind': kind.name});
    return VodHome(
      [
        for (final c in (j['categories'] as List))
          VodGroup('${c['i']}', '${c['n']}', (c['c'] as num).toInt())
      ],
      [for (final i in (j['continue'] as List)) _title(kind, i as Map)],
      [for (final i in (j['recent'] as List)) _title(kind, i as Map)],
      (j['total'] as num?)?.toInt() ?? 0,
      popular: [for (final i in (j['popular'] as List? ?? const [])) _title(kind, i as Map)],
    );
  }

  @override
  Future<(int, List<VodTitle>)> list(
      core.VodKind kind, String? group, int offset, int limit) async {
    final j = await _get('/api/vod/list', {
      'kind': kind.name,
      if (group != null) 'cat': group,
      'offset': '$offset',
      'limit': '$limit',
    });
    return (
      (j['total'] as num).toInt(),
      [for (final i in (j['items'] as List)) _title(kind, i as Map)]
    );
  }

  @override
  Future<(List<VodTitle>, List<VodTitle>)> search(String q) async {
    final j = await _get('/api/vod/search', {'q': q});
    return (
      [for (final i in (j['movies'] as List)) _title(core.VodKind.movie, i as Map)],
      [for (final i in (j['series'] as List)) _title(core.VodKind.series, i as Map)],
    );
  }

  @override
  Future<VodDetails> details(VodTitle t) async {
    final j = await _get(t.isSeries ? '/api/vod/series' : '/api/vod/movie', {'id': t.id});
    final title = _title(t.kind, j);
    final progress = (j['progress'] as Map?) ?? const {};
    return VodDetails(
      title: VodTitle(
        kind: t.kind,
        id: t.id,
        title: title.title,
        year: title.year ?? t.year,
        rating: title.rating ?? t.rating,
        poster: title.poster ?? t.poster,
      ),
      backdrop: _img(j['b']),
      plot: '${j['plot'] ?? ''}',
      genre: '${j['genre'] ?? ''}',
      cast: '${j['cast'] ?? ''}',
      director: '${j['director'] ?? ''}',
      duration: (j['dur'] as num?)?.toInt() ?? 0,
      date: j['date'] as String?,
      pos: (j['pos'] as num?)?.toInt(),
      dur: (j['pdur'] as num?)?.toInt(),
      latestEpisode: j['latest'] as String?,
      seasons: [
        for (final s in (j['seasons'] as List? ?? const []))
          VodSeason((s['n'] as num).toInt(), '${s['name']}', [
            for (final e in (s['eps'] as List))
              VodEpisode(
                id: '${e['i']}',
                season: (s['n'] as num).toInt(),
                number: (e['e'] as num?)?.toInt() ?? 0,
                title: '${e['t']}',
                plot: '${e['o'] ?? ''}',
                duration: (e['d'] as num?)?.toInt() ?? 0,
                still: _img(e['s']),
                date: e['date'] as String?,
                pos: (progress['${e['i']}'] as List?)?.first as int?,
                dur: (progress['${e['i']}'] as List?)?.last as int?,
              ),
          ]),
      ],
    );
  }

  @override
  Future<VodStream> play(VodPlayRequest r,
      {required String clientId, bool hls = false, int start = 0}) async {
    final res = await _post(
      '/api/vod/play',
      {
        'kind': r.episode != null ? 'episode' : 'movie',
        'id': r.episode?.id ?? r.title.id,
        if (r.episode != null) 'series': r.title.id,
        'clientId': clientId,
        'mode': hls ? 'hls' : 'file',
        'start': start,
      },
      timeout: const Duration(seconds: 60),
    );
    final j = res.body.isEmpty ? const {} : jsonDecode(res.body) as Map;
    if (res.statusCode == 409) throw VodBusy('${j['title'] ?? 'something else'}');
    if (res.statusCode != 200) throw FetchException('${j['error'] ?? 'It could not be started.'}');
    return VodStream(ServerApi.url(j['url'] as String).toString(),
        headers: ServerApi.headers, offset: (j['start'] as num?)?.toInt() ?? 0);
  }

  @override
  Future<void> ping(String clientId) async {
    try {
      await _post('/api/vod/ping', {'clientId': clientId}, timeout: const Duration(seconds: 8));
    } catch (_) {}
  }

  @override
  Future<void> saveProgress(VodPlayRequest r, int pos, int dur) async {
    try {
      await _post('/api/vod/progress', {
        'key': r.key,
        'pos': pos,
        'dur': dur,
        if (r.episode != null) ...{
          'series': r.title.id,
          'season': r.episode!.season,
          'episode': r.episode!.number,
        },
      });
    } catch (_) {}
  }

  @override
  Future<void> forget(VodTitle t) async {
    try {
      await _post('/api/vod/progress', {'remove': t.progressKey});
    } catch (_) {}
  }
}

// ------------------------------------------------------------------ direct

/// Signed in straight to a provider: lists come from it, and where things
/// were left off is kept on this device.
class DirectVodRepo implements VodRepo {
  final XtreamSource source;
  final SharedPreferences prefs;
  Future<core.VodLibrary>? _lib;
  final Map<String, core.SeriesInfo> _series = {};

  DirectVodRepo(this.source, this.prefs);

  /// The titles, once they're loaded.
  core.VodLibrary? loaded;
  bool get loading => _lib != null && loaded == null;

  /// Told when they are.
  void Function(core.VodLibrary)? onLoaded;

  Future<core.VodLibrary> get _library => _lib ??= source.loadVod()
    ..then((l) {
      loaded = l;
      onLoaded?.call(l);
    }, onError: (Object _) {
      _lib = null;
    });

  /// Loads the titles if they aren't yet.
  void load() => _library.ignore();

  static const _key = 'directVodProgress';

  Map<String, Map<String, dynamic>> _progress() {
    try {
      final j = jsonDecode(prefs.getString(_key) ?? '{}') as Map;
      return {for (final e in j.entries) '${e.key}': Map<String, dynamic>.from(e.value as Map)};
    } catch (_) {
      return {};
    }
  }

  void _write(Map<String, Map<String, dynamic>> m) {
    while (m.length > 2000) {
      m.remove(m.keys.first);
    }
    prefs.setString(_key, jsonEncode(m));
  }

  VodTitle _title(core.VodItem i, {Map<String, dynamic>? p, Map<String, dynamic>? s}) => VodTitle(
        kind: i.kind,
        id: i.id,
        title: i.title,
        year: i.year,
        rating: i.rating,
        poster: i.poster,
        genre: i.genre,
        plot: i.plot,
        backdrop: i.backdrop,
        pos: (p?['p'] as num?)?.toInt(),
        dur: (p?['d'] as num?)?.toInt(),
        episodeId: s?['e'] as String?,
        season: (s?['sn'] as num?)?.toInt(),
        episode: (s?['en'] as num?)?.toInt(),
      );

  @override
  Future<VodHome> home(core.VodKind kind) async {
    final lib = await _library;
    final m = _progress();
    final cont = <VodTitle>[];
    for (final e in m.entries.toList().reversed) {
      if (kind == core.VodKind.movie && e.key.startsWith('m:')) {
        final p = (e.value['p'] as num?)?.toInt() ?? 0, d = (e.value['d'] as num?)?.toInt() ?? 0;
        final i = lib.byId(kind, e.key.substring(2));
        if (i != null && p >= 30 && !(d > 0 && p > d * 0.95)) cont.add(_title(i, p: e.value));
      } else if (kind == core.VodKind.series && e.key.startsWith('s:')) {
        final i = lib.byId(kind, e.key.substring(2));
        if (i != null) cont.add(_title(i, p: m['e:${e.value['e']}'], s: e.value));
      }
      if (cont.length >= 30) break;
    }
    final all = lib.list(kind, null);
    return VodHome(
      [for (final c in lib.categories(kind)) VodGroup(c.id, c.name, lib.list(kind, c.id).length)],
      cont,
      [for (final i in all.take(30)) _title(i)],
      all.length,
      popular: [for (final i in lib.popular(kind)) _title(i)],
    );
  }

  @override
  Future<(int, List<VodTitle>)> list(
      core.VodKind kind, String? group, int offset, int limit) async {
    final all = (await _library).list(kind, group);
    return (all.length, [for (final i in all.skip(offset).take(limit)) _title(i)]);
  }

  @override
  Future<(List<VodTitle>, List<VodTitle>)> search(String q) async {
    final lib = await _library;
    return (
      [for (final i in lib.search(core.VodKind.movie, q, limit: 30)) _title(i)],
      [for (final i in lib.search(core.VodKind.series, q, limit: 30)) _title(i)],
    );
  }

  @override
  Future<VodDetails> details(VodTitle t) async {
    final m = _progress();
    if (!t.isSeries) {
      final info = await source.movieInfo(t.id);
      final p = m['m:${t.id}'];
      return VodDetails(
        title: t,
        backdrop: info.backdrops.firstOrNull,
        plot: info.plot,
        genre: info.genre,
        cast: info.cast,
        director: info.director,
        duration: info.durationSecs,
        date: info.releaseDate,
        pos: (p?['p'] as num?)?.toInt(),
        dur: (p?['d'] as num?)?.toInt(),
      );
    }
    final s = _series[t.id] = await source.seriesInfo(t.id);
    return VodDetails(
      title: t,
      backdrop: s.backdrops.firstOrNull,
      plot: s.plot.isEmpty ? (t.plot ?? '') : s.plot,
      genre: s.genre.isEmpty ? (t.genre ?? '') : s.genre,
      cast: s.cast,
      latestEpisode: m['s:${t.id}']?['e'] as String?,
      seasons: [
        for (final season in s.seasons)
          VodSeason(season.number, season.name, [
            for (final e in season.episodes)
              VodEpisode(
                id: e.id,
                season: e.season,
                number: e.number,
                title: e.title,
                plot: e.plot,
                duration: e.durationSecs,
                still: e.still,
                date: e.airDate,
                pos: (m['e:${e.id}']?['p'] as num?)?.toInt(),
                dur: (m['e:${e.id}']?['d'] as num?)?.toInt(),
              ),
          ]),
      ],
    );
  }

  @override
  Future<VodStream> play(VodPlayRequest r,
      {required String clientId, bool hls = false, int start = 0}) async {
    if (r.episode != null) {
      final s = _series[r.title.id] ??= await source.seriesInfo(r.title.id);
      final e = s.episode(r.episode!.id);
      return VodStream(source.vodUrl(r.episode!.id, e?.ext ?? 'mkv', series: true),
          headers: const {'User-Agent': userAgent});
    }
    final item = (await _library).byId(core.VodKind.movie, r.title.id);
    return VodStream(source.vodUrl(r.title.id, item?.ext ?? 'mp4'),
        headers: const {'User-Agent': userAgent});
  }

  @override
  Future<void> ping(String clientId) async {}

  @override
  Future<void> saveProgress(VodPlayRequest r, int pos, int dur) async {
    final m = _progress();
    final t = DateTime.now().millisecondsSinceEpoch;
    m.remove(r.key);
    m[r.key] = {'p': pos, 'd': dur, 't': t};
    final e = r.episode;
    if (e != null) {
      m.remove('s:${r.title.id}');
      m['s:${r.title.id}'] = {'e': e.id, 'sn': e.season, 'en': e.number, 't': t};
    }
    _write(m);
  }

  @override
  Future<void> forget(VodTitle t) async {
    final m = _progress();
    if (m.remove(t.progressKey) != null) _write(m);
  }
}

/// "1h 46m", "42m".
String runtime(int secs) {
  if (secs <= 0) return '';
  final h = secs ~/ 3600, m = (secs % 3600) ~/ 60;
  return h > 0 ? '${h}h ${m}m' : '${m}m';
}

/// "1:02:03" / "4:05".
String clock(int secs) {
  final s = secs < 0 ? 0 : secs;
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, x = s % 60;
  final mm = m.toString().padLeft(h > 0 ? 2 : 1, '0');
  return '${h > 0 ? '$h:' : ''}$mm:${x.toString().padLeft(2, '0')}';
}
