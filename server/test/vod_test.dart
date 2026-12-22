import 'dart:convert';
import 'dart:io';

import 'package:lumen_core/models.dart';
import 'package:lumen_server/api.dart';
import 'package:lumen_server/auth.dart';
import 'package:lumen_server/catalog.dart';
import 'package:lumen_server/config.dart';
import 'package:lumen_server/services.dart';
import 'package:lumen_server/streams.dart';
import 'package:lumen_server/vod.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const a = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', b = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

/// A tiny Xtream provider: one live channel, two movies, one series, and a
/// movie file that honours Range requests.
Future<HttpServer> fakeProvider(List<String> fileRequests) async {
  final file = List<int>.generate(1000, (i) => i % 256);
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  s.listen((req) async {
    final q = req.uri.queryParameters;
    final res = req.response;
    Object? body;
    if (req.uri.path == '/player_api.php') {
      body = switch (q['action']) {
        null => {
            'user_info': {'auth': 1, 'status': 'Active'}
          },
        'get_live_categories' => [
            {'category_id': '1', 'category_name': 'News'}
          ],
        'get_live_streams' => [
            {'stream_id': 1, 'name': 'News 1', 'category_id': '1'}
          ],
        'get_vod_categories' => [
            {'category_id': '5', 'category_name': 'Movie-Drama'}
          ],
        'get_vod_streams' => [
            {
              'stream_id': 20,
              'name': 'Old (1990)',
              'added': '1',
              'category_id': '5',
              'stream_icon': 'http://${req.requestedUri.authority}/p20.jpg',
              'container_extension': 'mkv'
            },
            {'stream_id': 21, 'name': 'New (2024)', 'added': '9', 'category_id': '5'},
          ],
        'get_series_categories' => [
            {'category_id': '7', 'category_name': 'Series-Crime'}
          ],
        'get_series' => [
            {'series_id': 30, 'name': 'Show (2020)', 'category_id': '7', 'last_modified': '5'}
          ],
        'get_vod_info' => {
            'info': {'plot': 'A plot.', 'duration_secs': 600},
            'movie_data': {'container_extension': 'mkv'}
          },
        'get_series_info' => {
            'info': {'title': 'Show'},
            'episodes': {
              '1': [
                {'id': '301', 'episode_num': 1, 'title': 'Show - S01E01 - Pilot', 'season': 1},
                {'id': '302', 'episode_num': 2, 'title': 'Two', 'season': 1},
              ]
            }
          },
        _ => [],
      };
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(body));
    } else if (req.uri.path.startsWith('/movie/') || req.uri.path.startsWith('/series/')) {
      fileRequests.add('${req.uri.path} ${req.headers.value('range') ?? ''}');
      final range = RegExp(r'bytes=(\d+)-').firstMatch(req.headers.value('range') ?? '');
      final from = range == null ? 0 : int.parse(range.group(1)!);
      res.statusCode = range == null ? 200 : 206;
      res.headers.contentType = ContentType('video', 'x-matroska');
      res.headers.contentLength = file.length - from;
      if (range != null) res.headers.set('content-range', 'bytes $from-${file.length - 1}/${file.length}');
      res.add(file.sublist(from));
    } else {
      res.statusCode = 404;
    }
    await res.close();
  });
  return s;
}

void main() {
  late HttpServer provider;
  late Directory dir;
  late Api api;
  late Services services;
  late StreamManager streams;
  late String cookie;
  final fileRequests = <String>[];

  setUp(() async {
    fileRequests.clear();
    provider = await fakeProvider(fileRequests);
    dir = await Directory.systemTemp.createTemp('vod');
    streams = StreamManager(
      hlsRoot: '${dir.path}/hls',
      start: (c, d) => Process.start('sleep', ['600']),
    );
    services = Services([
      SourceConfig(
          id: 's1',
          name: 'P',
          xtreamServer: 'http://127.0.0.1:${provider.port}',
          xtreamUser: 'user',
          xtreamPass: 'secret'),
    ], cacheDir: '${dir.path}/cache', dataDir: '${dir.path}/data', streams: streams);
    await services.load();
    await services.catalog.refresh();
    final auth = Auth(user: 'u', password: 'password1', secret: 'x' * 40);
    cookie = 'lumen_session=${auth.issue()}';
    api = Api(
        auth: auth,
        services: services,
        streams: streams,
        vpn: VpnCheck(),
        requireMullvad: false,
        webDir: '${dir.path}/web');
  });

  tearDown(() async {
    await streams.shutdown();
    await provider.close(force: true);
    await dir.delete(recursive: true);
  });

  Future<(int, dynamic)> call(String method, String path, [Object? body, Map<String, String>? h]) async {
    final res = await api.handler(Request(method, Uri.parse('http://lumen$path'),
        headers: {'cookie': cookie, ...?h}, body: body == null ? null : jsonEncode(body)));
    final text = await res.readAsString();
    dynamic j;
    try {
      j = jsonDecode(text);
    } catch (_) {
      j = text;
    }
    return (res.statusCode, j);
  }

  test('home lists groups and newest first, with poster tokens, never provider addresses', () async {
    final (code, j) = await call('GET', '/api/vod/home?kind=movie');
    expect(code, 200);
    expect(j['categories'], [
      {'i': '5', 'n': 'Drama', 'c': 2}
    ]);
    expect([for (final i in j['recent']) i['t']], ['New', 'Old']);
    expect(j['recent'][1]['p'], matches(RegExp(r'^[0-9a-f]{24}$')));
    final text = jsonEncode(j);
    expect(text, isNot(contains('127.0.0.1')));
    expect(text, isNot(contains('secret')));
    final (_, st) = await call('GET', '/api/status');
    expect(st['vod'], true);
  });

  test('series details have seasons and tidy episode names', () async {
    final (code, j) = await call('GET', '/api/vod/series?id=30');
    expect(code, 200);
    final eps = j['seasons'][0]['eps'] as List;
    expect([for (final e in eps) e['t']], ['Pilot', 'Two']);
  });

  test('playing a movie passes Range through to the provider, for this viewer only', () async {
    final (code, j) = await call('POST', '/api/vod/play', {'kind': 'movie', 'id': '20', 'clientId': a});
    expect(code, 200);
    final url = j['url'] as String;
    expect(url, matches(RegExp(r'^/media/[0-9a-f]{32}/a{32}/play\.mkv$')));
    final res = await api.handler(
        Request('GET', Uri.parse('http://lumen$url'), headers: {'cookie': cookie, 'range': 'bytes=900-'}));
    expect(res.statusCode, 206);
    expect(res.headers['content-range'], 'bytes 900-999/1000');
    final bytes = await res.read().expand((x) => x).toList();
    expect(bytes.length, 100);
    expect(bytes.first, 900 % 256);
    expect(fileRequests.single, '/movie/user/secret/20.mkv bytes=900-');

    // Someone else can't start something else meanwhile; the viewer can.
    final (busy, bj) = await call('POST', '/api/vod/play', {'kind': 'movie', 'id': '21', 'clientId': b});
    expect(busy, 409);
    expect(bj['title'], 'Old');
    expect(streams.ping(a), isTrue);
    final (again, _) =
        await call('POST', '/api/vod/play', {'kind': 'episode', 'id': '302', 'series': '30', 'clientId': a});
    expect(again, 200);
    expect(streams.status()!['title'], 'Show S1 E2');

    // The old address stops working once the stream changed.
    final old = await api.handler(Request('GET', Uri.parse('http://lumen$url'), headers: {'cookie': cookie}));
    expect(old.statusCode, 410);
  });

  test('media needs a login', () async {
    final (_, j) = await call('POST', '/api/vod/play', {'kind': 'movie', 'id': '20', 'clientId': a});
    final res = await api.handler(Request('GET', Uri.parse('http://lumen${j['url']}')));
    expect(res.statusCode, 401);
  });

  test('progress: continue watching shows unfinished movies and series by latest episode', () async {
    await call('POST', '/api/vod/progress', {'key': 'm:20', 'pos': 120, 'dur': 600});
    await call('POST', '/api/vod/progress', {'key': 'm:21', 'pos': 599, 'dur': 600}); // finished
    await call('POST', '/api/vod/progress',
        {'key': 'e:301', 'pos': 50, 'dur': 100, 'series': '30', 'season': 1, 'episode': 1});
    final (_, m) = await call('GET', '/api/vod/home?kind=movie');
    expect([for (final i in m['continue']) i['i']], ['20']);
    expect(m['continue'][0]['pos'], 120);
    final (_, s) = await call('GET', '/api/vod/home?kind=series');
    expect(s['continue'][0]['ep'], {'i': '301', 'sn': 1, 'en': 1});
    final (_, d) = await call('GET', '/api/vod/series?id=30');
    expect(d['progress'], {
      '301': [50, 100]
    });
    await call('POST', '/api/vod/progress', {'remove': 's:30'});
    final (_, s2) = await call('GET', '/api/vod/home?kind=series');
    expect(s2['continue'], isEmpty);
    expect((await call('POST', '/api/vod/progress', {'key': '../x', 'pos': 1})).$1, 400);
  });

  test('progress survives a restart', () async {
    final p = await services.progress();
    p.record(key: 'm:20', pos: 42, dur: 600);
    await p.flush();
    final again = ProgressStore('${dir.path}/data', 's1');
    await again.load();
    expect(again['m:20']!['p'], 42);
  });

  test('converted movies: watched segments are deleted and ffmpeg pauses far ahead', () async {
    final m = StreamManager(hlsRoot: '${dir.path}/hls2', start: (c, d) async => throw 'unused', maxAhead: 5);
    addTearDown(m.shutdown);
    final item = Channel(id: 'vod:movie:1', number: 0, name: 'M', url: 'x', categoryId: '');
    final r = await m.watchVod(item, a, start: (c, d) async {
      for (var i = 0; i < 20; i++) {
        File('${d.path}/seg_${i.toString().padLeft(6, '0')}.ts').writeAsStringSync('x');
      }
      File('${d.path}/index.m3u8').writeAsStringSync('#EXTM3U\nseg_000000.ts\n');
      return Process.start('sleep', ['600']);
    }) as WatchOk;
    m.segmentServed(r.sessionId, 10);
    await m.pace();
    final left = m.sessionDir(r.sessionId)!.listSync().map((e) => e.uri.pathSegments.last).toList();
    expect(left.where((n) => n.startsWith('seg_')).length, 16); // 0..3 deleted
    expect(m.current!.paused, isTrue); // 19 is 9 ahead of 10 > 5
    m.segmentServed(r.sessionId, 19);
    await m.pace();
    expect(m.current!.paused, isFalse);
  });
}
