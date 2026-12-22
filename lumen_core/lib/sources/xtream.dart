import 'dart:convert';

import 'dart:isolate';

import '../models.dart';
import '../vod.dart';
import 'adult_filter.dart';
import 'net.dart';
import 'source.dart';

/// Xtream Codes API (`player_api.php`).
class XtreamSource implements PlaylistSource {
  /// Base URL ending in `/`, e.g. `http://host:8080/`.
  final String server;
  final String username;
  final String password;

  /// Live stream container: `ts` or `m3u8`.
  final String ext;

  XtreamSource({
    required String server,
    required this.username,
    required this.password,
    this.ext = 'ts',
  }) : server = normalizeServer(server);

  static String normalizeServer(String s) {
    var t = s.trim();
    if (!t.contains('://')) t = 'http://$t';
    if (!t.endsWith('/')) t = '$t/';
    return t;
  }

  /// Recognises `http://host/get.php?username=U&password=P&...` and
  /// `player_api.php` links.
  static XtreamSource? tryParse(String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null || !u.hasScheme || u.host.isEmpty) return null;
    final user = u.queryParameters['username'];
    final pass = u.queryParameters['password'];
    if (user == null || pass == null) return null;
    if (!(u.path.endsWith('get.php') || u.path.endsWith('player_api.php'))) {
      return null;
    }
    final dir = u.path.substring(0, u.path.lastIndexOf('/') + 1);
    final base = Uri(
      scheme: u.scheme,
      host: u.host,
      port: u.hasPort ? u.port : null,
      path: dir.isEmpty ? '/' : dir,
    ).toString();
    final out = u.queryParameters['output'];
    return XtreamSource(
      server: base,
      username: user,
      password: pass,
      ext: (out == 'm3u8' || out == 'hls') ? 'm3u8' : 'ts',
    );
  }

  @override
  String get label => Uri.parse(server).host;

  @override
  Map<String, dynamic> toJson() => {
        'type': 'xtream',
        'server': server,
        'username': username,
        'password': password,
        'ext': ext,
      };

  Uri _api([Map<String, String> extra = const {}]) =>
      Uri.parse('${server}player_api.php').replace(queryParameters: {
        'username': username,
        'password': password,
        ...extra,
      });

  @override
  Future<Library> load() async {
    final info = jsonDecode(await fetchText(_api(), timeout: const Duration(seconds: 30)));
    final user = info is Map ? info['user_info'] : null;
    if (user is! Map || '${user['auth']}' != '1') {
      throw FetchException('Login rejected. Check the username and password.');
    }
    final status = _str(user['status']);
    if (status.isNotEmpty && status.toLowerCase() != 'active') {
      throw FetchException('Account status is "$status".');
    }
    final parts = await Future.wait([
      fetchText(_api({'action': 'get_live_categories'})),
      fetchText(_api({'action': 'get_live_streams'})),
    ]);
    final args = [parts[0], parts[1], server, username, password, ext];
    return Isolate.run(() => parseXtreamLive(args));
  }

  /// Every movie and series, with their groups (big: tens of thousands).
  Future<VodLibrary> loadVod() async {
    const t = Duration(seconds: 120);
    final parts = await Future.wait([
      fetchText(_api({'action': 'get_vod_categories'}), timeout: t),
      fetchText(_api({'action': 'get_vod_streams'}), timeout: t),
      fetchText(_api({'action': 'get_series_categories'}), timeout: t),
      fetchText(_api({'action': 'get_series'}), timeout: t),
    ]);
    return Isolate.run(() {
      final (mc, m) = parseVodList(['movie', parts[0], parts[1]]);
      final (sc, s) = parseVodList(['series', parts[2], parts[3]]);
      return VodLibrary(movieCategories: mc, seriesCategories: sc, movies: m, series: s);
    });
  }

  Future<MovieInfo> movieInfo(String id) async => parseMovieInfo(await fetchText(
      _api({'action': 'get_vod_info', 'vod_id': id}),
      timeout: const Duration(seconds: 20)));

  Future<SeriesInfo> seriesInfo(String id) async => parseSeriesInfo(await fetchText(
      _api({'action': 'get_series_info', 'series_id': id}),
      timeout: const Duration(seconds: 30)));

  /// Address of a movie ([series] false) or an episode file.
  String vodUrl(String id, String ext, {bool series = false}) {
    final u = Uri.encodeComponent(username), p = Uri.encodeComponent(password);
    final safeExt = RegExp(r'^[a-z0-9]{1,5}$').hasMatch(ext) ? ext : 'mp4';
    return '$server${series ? 'series' : 'movie'}/$u/$p/$id.$safeExt';
  }

  @override
  String? guideUrl(Library lib) => Uri.parse('${server}xmltv.php')
      .replace(queryParameters: {'username': username, 'password': password}).toString();

  @override
  Future<List<Programme>> guideFor(Channel channel) async {
    final body = jsonDecode(await fetchText(
      _api({'action': 'get_short_epg', 'stream_id': channel.id, 'limit': '8'}),
      timeout: const Duration(seconds: 20),
    ));
    final list = body is Map ? body['epg_listings'] : null;
    if (list is! List) return const [];
    final out = <Programme>[];
    for (final e in list) {
      if (e is! Map) continue;
      final start = _ts(e['start_timestamp']);
      final end = _ts(e['stop_timestamp']);
      if (start == null || end == null) continue;
      out.add(Programme(
        title: _b64(e['title']),
        description: _b64(e['description']),
        start: start,
        end: end,
      ));
    }
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }
}

String _str(dynamic v) => v == null ? '' : '$v'.trim();

String _b64(dynamic v) {
  final s = _str(v);
  if (s.isEmpty) return '';
  try {
    return utf8.decode(base64.decode(s), allowMalformed: true).trim();
  } catch (_) {
    return s;
  }
}

DateTime? _ts(dynamic v) {
  final n = int.tryParse(_str(v));
  if (n == null) return null;
  return DateTime.fromMillisecondsSinceEpoch(n * 1000, isUtc: true).toLocal();
}

/// Runs in an isolate. Args: [categoriesJson, streamsJson, server, user, pass, ext].
Library parseXtreamLive(List<String> a) {
  List asList(dynamic v) => v is List ? v : const [];
  final server = a[2], user = a[3], pass = a[4], ext = a[5];

  final cats = <Category>[];
  final blockedCats = <String>{};
  for (final c in asList(jsonDecode(a[0]))) {
    if (c is! Map) continue;
    final id = _str(c['category_id']);
    final name = _str(c['category_name']);
    if (looksAdult(name) || flaggedAdult(c['is_adult'])) {
      blockedCats.add(id);
      continue;
    }
    cats.add(Category(id, name.isEmpty ? 'Unnamed' : name));
  }

  final streams = asList(jsonDecode(a[1])).whereType<Map>().toList();
  // Panels usually return streams in channel-number order already; respect `num` when present.
  streams.sort((x, y) {
    final nx = int.tryParse(_str(x['num'])) ?? 1 << 30;
    final ny = int.tryParse(_str(y['num'])) ?? 1 << 30;
    return nx.compareTo(ny);
  });

  final u = Uri.encodeComponent(user), p = Uri.encodeComponent(pass);
  final channels = <Channel>[];
  for (final s in streams) {
    final id = _str(s['stream_id']);
    if (id.isEmpty) continue;
    final logo = _str(s['stream_icon']);
    final epg = _str(s['epg_channel_id']);
    final name = _str(s['name']);
    if (blockedCats.contains(_str(s['category_id'])) ||
        looksAdult(name) ||
        flaggedAdult(s['is_adult'])) {
      continue;
    }
    channels.add(Channel(
      id: id,
      number: channels.length + 1,
      name: name.isEmpty ? 'Channel $id' : name,
      url: '${server}live/$u/$p/$id.$ext',
      logo: logo.isEmpty ? null : logo,
      categoryId: _str(s['category_id']),
      epgId: epg.isEmpty ? null : epg,
    ));
  }

  final used = {for (final c in channels) c.categoryId};
  return Library([
    for (final c in cats)
      if (used.contains(c.id)) c
  ], channels);
}
