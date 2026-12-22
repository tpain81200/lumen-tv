part of 'api.dart';

final _vodIdRe = RegExp(r'^[A-Za-z0-9_-]{1,40}$');
final _rangeRe = RegExp(r'^bytes=\d*-\d*$');
final _mediaFileRe = RegExp(r'^play\.([a-z0-9]{1,5})$');

/// Movies and series: browsing, details, playing and where you left off.
extension VodRoutes on Api {
  ImageStore get _images => services.images;

  Map<String, dynamic> _item(VodItem i, {bool long = false}) => {
        'i': i.id,
        't': i.title,
        if (i.year != null) 'y': i.year,
        if (i.rating != null) 'r': (i.rating! * 10).round() / 10,
        if (i.poster != null) 'p': _images.token(i.poster!),
        if (long && i.genre != null) 'g': i.genre,
        if (long && i.plot != null) 'o': i.plot,
        if (long && i.backdrop != null) 'b': _images.token(i.backdrop!),
      };

  VodKind? _kind(Request r) => switch (r.url.queryParameters['kind']) {
        'movie' => VodKind.movie,
        'series' => VodKind.series,
        _ => null,
      };

  Future<Response> _vod(Request r, String path) async {
    final vod = services.vod;
    if (vod == null) {
      return _json({'error': 'This service has no movies or series.'}, status: 404);
    }
    switch ((r.method, path)) {
      case ('GET', 'home'):
        return _vodHome(r, vod);
      case ('GET', 'list'):
        return _vodList(r, vod);
      case ('GET', 'search'):
        final q = (r.url.queryParameters['q'] ?? '').trim();
        final lib = await vod.get();
        if (lib == null || q.isEmpty || q.length > 100) return _json({'movies': [], 'series': []});
        return _json({
          'movies': [for (final i in lib.search(VodKind.movie, q, limit: 30)) _item(i)],
          'series': [for (final i in lib.search(VodKind.series, q, limit: 30)) _item(i)],
        });
      case ('GET', 'movie'):
        return _vodMovie(r, vod);
      case ('GET', 'series'):
        return _vodSeries(r, vod);
      case ('POST', 'play'):
        return _vodPlay(r, vod);
      case ('POST', 'ping'):
        final b = await _body(r);
        final cid = '${b['clientId'] ?? ''}';
        return _json({'ok': _hexRe.hasMatch(cid) && streams.ping(cid)});
      case ('POST', 'progress'):
        return _vodProgress(r);
    }
    if (r.method == 'GET' && path.startsWith('img/')) {
      final img = await _images.get(path.substring(4));
      if (img == null) return Response(204, headers: {'cache-control': 'private, max-age=3600'});
      return Response.ok(img.$1,
          headers: {'content-type': img.$2, 'cache-control': 'private, max-age=604800'});
    }
    return _json({'error': 'not found'}, status: 404);
  }

  Future<Response> _vodHome(Request r, VodCatalog vod) async {
    final kind = _kind(r);
    if (kind == null) return _json({'error': 'bad request'}, status: 400);
    final lib = await vod.get();
    if (lib == null) {
      return _json({'error': vod.error ?? 'Movies and series could not be loaded.'}, status: 502);
    }
    final progress = await services.progress();
    final cont = <Map<String, dynamic>>[];
    for (final (key, e) in progress.continuing(limit: 60)) {
      if (kind == VodKind.movie && key.startsWith('m:')) {
        final i = lib.byId(VodKind.movie, key.substring(2));
        if (i == null) continue;
        cont.add({..._item(i), 'k': key, 'pos': e['p'], 'dur': e['d']});
      } else if (kind == VodKind.series && key.startsWith('s:')) {
        final i = lib.byId(VodKind.series, key.substring(2));
        if (i == null) continue;
        final ep = progress['e:${e['e']}'];
        cont.add({
          ..._item(i),
          'k': key,
          'ep': {'i': e['e'], 'sn': e['sn'], 'en': e['en']},
          if (ep != null) ...{'pos': ep['p'], 'dur': ep['d']},
        });
      }
      if (cont.length >= 30) break;
    }
    final all = lib.list(kind, null);
    return _json({
      'categories': [
        for (final c in lib.categories(kind)) {'i': c.id, 'n': c.name, 'c': lib.list(kind, c.id).length},
      ],
      'total': all.length,
      'continue': cont,
      'recent': [for (final i in all.take(30)) _item(i, long: true)],
      'popular': [for (final i in lib.popular(kind)) _item(i, long: true)],
    });
  }

  Future<Response> _vodList(Request r, VodCatalog vod) async {
    final kind = _kind(r);
    final q = r.url.queryParameters;
    final cat = q['cat'];
    if (kind == null || (cat != null && !_idRe.hasMatch(cat))) {
      return _json({'error': 'bad request'}, status: 400);
    }
    final lib = await vod.get();
    if (lib == null) return _json({'error': vod.error ?? 'not loaded'}, status: 502);
    final all = lib.list(kind, cat);
    final offset = (int.tryParse(q['offset'] ?? '') ?? 0).clamp(0, all.length);
    final limit = (int.tryParse(q['limit'] ?? '') ?? 40).clamp(1, 120);
    return _json({
      'total': all.length,
      'items': [for (final i in all.skip(offset).take(limit)) _item(i, long: true)],
    });
  }

  Future<Response> _vodMovie(Request r, VodCatalog vod) async {
    final id = r.url.queryParameters['id'] ?? '';
    if (!_vodIdRe.hasMatch(id)) return _json({'error': 'bad request'}, status: 400);
    final lib = await vod.get();
    final item = lib?.byId(VodKind.movie, id);
    final MovieInfo m;
    try {
      m = await vod.movie(id);
    } catch (e) {
      return _json({'error': redactUrls(describeError(e), '')}, status: 502);
    }
    final p = (await services.progress())['m:$id'];
    final poster = m.poster ?? item?.poster;
    return _json({
      'i': id,
      't': item?.title ?? 'Movie',
      if (item?.year != null) 'y': item!.year,
      if ((m.rating ?? item?.rating) != null) 'r': (((m.rating ?? item!.rating!) * 10).round()) / 10,
      if (poster != null) 'p': _images.token(poster),
      if (m.backdrops.isNotEmpty) 'b': _images.token(m.backdrops.first),
      'plot': m.plot,
      'genre': m.genre,
      'cast': m.cast,
      'director': m.director,
      'dur': m.durationSecs,
      if (m.releaseDate != null) 'date': m.releaseDate,
      if (p != null) 'pos': p['p'],
      if (p != null) 'pdur': p['d'],
    });
  }

  Future<Response> _vodSeries(Request r, VodCatalog vod) async {
    final id = r.url.queryParameters['id'] ?? '';
    if (!_vodIdRe.hasMatch(id)) return _json({'error': 'bad request'}, status: 400);
    final lib = await vod.get();
    final item = lib?.byId(VodKind.series, id);
    final SeriesInfo s;
    try {
      s = await vod.series(id);
    } catch (e) {
      return _json({'error': redactUrls(describeError(e), '')}, status: 502);
    }
    final progress = await services.progress();
    final seen = <String, List<int>>{};
    for (final season in s.seasons) {
      for (final e in season.episodes) {
        final p = progress['e:${e.id}'];
        if (p != null) seen[e.id] = [(p['p'] as num).toInt(), (p['d'] as num).toInt()];
      }
    }
    final latest = progress['s:$id'];
    final poster = s.poster ?? item?.poster;
    return _json({
      'i': id,
      't': item?.title ?? (s.title.isEmpty ? 'Series' : s.title),
      if ((item?.year ?? s.year) != null) 'y': item?.year ?? s.year,
      if ((s.rating ?? item?.rating) != null) 'r': (((s.rating ?? item!.rating!) * 10).round()) / 10,
      if (poster != null) 'p': _images.token(poster),
      if (s.backdrops.isNotEmpty) 'b': _images.token(s.backdrops.first),
      'plot': s.plot.isEmpty ? (item?.plot ?? '') : s.plot,
      'genre': s.genre.isEmpty ? (item?.genre ?? '') : s.genre,
      'cast': s.cast,
      'seasons': [
        for (final season in s.seasons)
          {
            'n': season.number,
            'name': season.name,
            'eps': [
              for (final e in season.episodes)
                {
                  'i': e.id,
                  'e': e.number,
                  't': e.title,
                  if (e.plot.isNotEmpty) 'o': e.plot,
                  if (e.durationSecs > 0) 'd': e.durationSecs,
                  if (e.still != null) 's': _images.token(e.still!),
                  if (e.airDate != null) 'date': e.airDate,
                },
            ],
          },
      ],
      'progress': seen,
      if (latest != null) 'latest': latest['e'],
    });
  }

  Future<Response> _vodPlay(Request r, VodCatalog vod) async {
    final b = await _body(r);
    final cid = '${b['clientId'] ?? ''}';
    final kind = '${b['kind'] ?? ''}';
    final id = '${b['id'] ?? ''}';
    final mode = b['mode'] == 'hls' ? 'hls' : 'file';
    final start = ((b['start'] as num?)?.toInt() ?? 0).clamp(0, 24 * 3600);
    if (!_hexRe.hasMatch(cid) || !_vodIdRe.hasMatch(id) || !(kind == 'movie' || kind == 'episode')) {
      return _json({'error': 'bad request'}, status: 400);
    }
    String url, title, ext;
    if (kind == 'movie') {
      final lib = await vod.get();
      final item = lib?.byId(VodKind.movie, id);
      if (item == null) return _json({'error': 'unknown movie'}, status: 404);
      ext = item.ext;
      title = item.title;
      url = vod.source.vodUrl(id, ext);
    } else {
      final sid = '${b['series'] ?? ''}';
      if (!_vodIdRe.hasMatch(sid)) return _json({'error': 'bad request'}, status: 400);
      final SeriesInfo s;
      try {
        s = await vod.series(sid);
      } catch (e) {
        return _json({'error': redactUrls(describeError(e), '')}, status: 502);
      }
      final e = s.episode(id);
      if (e == null) return _json({'error': 'unknown episode'}, status: 404);
      ext = e.ext;
      final name = (await vod.get())?.byId(VodKind.series, sid)?.title ?? s.title;
      title = '$name ${e.label}';
      url = vod.source.vodUrl(id, ext, series: true);
    }
    if (requireMullvad && !vpn.ok) {
      unawaited(vpn.run());
      return _json({'error': 'Mullvad is not connected, so streams are blocked.', 'vpn': vpn.toJson()},
          status: 503);
    }
    final item = Channel(id: 'vod:$kind:$id', number: 0, name: title, url: url, categoryId: '');
    final res = await streams.watchVod(item, cid,
        start: mode == 'hls' ? ffmpegVodStarter(ffmpeg, start) : null);
    return switch (res) {
      WatchOk(:final sessionId) => _json(mode == 'hls'
          ? {'url': '/hls/$sessionId/$cid/index.m3u8', 'start': start}
          : {'url': '/media/$sessionId/$cid/play.${RegExp(r'^[a-z0-9]{1,5}$').hasMatch(ext) ? ext : 'mp4'}'}),
      WatchBusy(:final channel, :final viewers) => _json(
          {'busy': true, 'channelId': channel.id, 'title': channel.name, 'viewers': viewers},
          status: 409),
      WatchFailed(:final message) => _json({'error': message}, status: 502),
    };
  }

  Future<Response> _vodProgress(Request r) async {
    final b = await _body(r);
    final store = await services.progress();
    final remove = b['remove'];
    if (remove is String) {
      if (!ProgressStore.keyRe.hasMatch(remove)) return _json({'error': 'bad request'}, status: 400);
      store.remove(remove);
      return _json({'ok': true});
    }
    final key = '${b['key'] ?? ''}';
    final pos = (b['pos'] as num?)?.toInt();
    final dur = (b['dur'] as num?)?.toInt() ?? 0;
    final series = b['series'] is String ? b['series'] as String : null;
    if (!ProgressStore.keyRe.hasMatch(key) ||
        key.startsWith('s:') ||
        pos == null ||
        pos < 0 ||
        (series != null && !_vodIdRe.hasMatch(series))) {
      return _json({'error': 'bad request'}, status: 400);
    }
    store.record(
      key: key,
      pos: pos,
      dur: dur < 0 ? 0 : dur,
      seriesId: series,
      season: (b['season'] as num?)?.toInt(),
      episode: (b['episode'] as num?)?.toInt(),
    );
    return _json({'ok': true});
  }

  /// The apps play a movie file through here: their requests (with Range,
  /// so they can seek) are passed to the provider through the VPN.
  Future<Response> _media(Request r, String path) async {
    if (!auth.isAuthed(r)) return Response(401);
    final parts = path.split('/');
    final file = parts.length == 3 ? _mediaFileRe.firstMatch(parts[2]) : null;
    if (file == null || !_hexRe.hasMatch(parts[0]) || !_hexRe.hasMatch(parts[1])) {
      return Response.notFound('');
    }
    final s = streams.current;
    final upstream = s?.proxyUrl;
    if (s == null || s.id != parts[0] || upstream == null || !streams.ping(parts[1])) {
      return Response(410, body: 'stream ended');
    }
    final cid = parts[1];
    final client = HttpClient()
      ..userAgent = userAgent
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 5);
    var closed = false;
    void close() {
      if (closed) return;
      closed = true;
      s.onStop.remove(close);
      client.close(force: true);
    }

    s.onStop.add(close);
    try {
      final req = await client.getUrl(Uri.parse(upstream));
      req.followRedirects = true;
      req.maxRedirects = 5;
      final range = r.headers['range'];
      if (range != null && _rangeRe.hasMatch(range)) req.headers.set(HttpHeaders.rangeHeader, range);
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode != 200 && res.statusCode != 206) {
        close();
        log('provider answered ${res.statusCode} for ${s.channel.name}');
        return Response(502, body: 'The provider answered ${res.statusCode}.');
      }
      final headers = <String, String>{
        'content-type': _videoType(file.group(1)!),
        'accept-ranges': 'bytes',
        'cache-control': 'no-store',
        if (res.contentLength >= 0) 'content-length': '${res.contentLength}',
        if (res.headers.value(HttpHeaders.contentRangeHeader) != null)
          'content-range': res.headers.value(HttpHeaders.contentRangeHeader)!,
      };
      StreamSubscription<List<int>>? sub;
      var lastPing = DateTime.now();
      late final StreamController<List<int>> out;
      out = StreamController<List<int>>(
        onListen: () {
          sub = res.listen(
            (data) {
              out.add(data);
              final t = DateTime.now();
              if (t.difference(lastPing) > const Duration(seconds: 5)) {
                lastPing = t;
                streams.ping(cid);
              }
            },
            onError: (Object _) {
              close();
              out.close();
            },
            onDone: () {
              close();
              out.close();
            },
            cancelOnError: true,
          );
        },
        onPause: () => sub?.pause(),
        onResume: () => sub?.resume(),
        onCancel: () async {
          close();
          await sub?.cancel();
        },
      );
      return Response(res.statusCode, body: out.stream, headers: headers);
    } catch (e) {
      close();
      return Response(502, body: 'Could not reach the provider.');
    }
  }

  static String _videoType(String ext) => switch (ext) {
        'mkv' => 'video/x-matroska',
        'avi' => 'video/x-msvideo',
        'ts' => 'video/mp2t',
        'webm' => 'video/webm',
        'mov' => 'video/quicktime',
        _ => 'video/mp4',
      };
}
