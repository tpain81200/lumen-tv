import 'dart:io';

import 'package:lumen_server/config.dart';
import 'package:lumen_server/services.dart';
import 'package:lumen_server/streams.dart';
import 'package:test/test.dart';

void main() {
  const base = {
    'LUMEN_APP_USER': 'u',
    'LUMEN_APP_PASSWORD': 'password1',
    'LUMEN_SESSION_SECRET': '0123456789abcdef0123456789abcdef',
  };

  test('numbered services are read in order; incomplete ones are skipped', () {
    final c = Config.fromEnvironment({
      ...base,
      'LUMEN_SOURCE_1_NAME': 'Paid',
      'LUMEN_SOURCE_1_XTREAM_SERVER': 'http://x:8080',
      'LUMEN_SOURCE_1_XTREAM_USERNAME': 'a',
      'LUMEN_SOURCE_1_XTREAM_PASSWORD': 'b',
      'LUMEN_SOURCE_2_NAME': 'Free',
      'LUMEN_SOURCE_2_PLAYLIST_URL': 'https://example.com/us.m3u',
      'LUMEN_SOURCE_3_NAME': 'Broken',
      'LUMEN_SOURCE_3_XTREAM_SERVER': 'http://y',
    });
    expect(c.sources.map((s) => '${s.id}:${s.name}'), ['s1:Paid', 's2:Free']);
  });

  test('the old single-service settings still work', () {
    final c = Config.fromEnvironment({...base, 'LUMEN_PLAYLIST_URL': 'https://e.com/a.m3u'});
    expect(c.sources.single.id, 'main');
  });

  test('switching is remembered and keeps favourites per service', () async {
    final dir = await Directory.systemTemp.createTemp('svc');
    addTearDown(() => dir.delete(recursive: true));
    final cfgs = const [
      SourceConfig(id: 's1', name: 'A', playlistUrl: 'http://127.0.0.1:1/a.m3u'),
      SourceConfig(id: 's2', name: 'B', playlistUrl: 'http://127.0.0.1:1/b.m3u'),
    ];
    StreamManager mgr() =>
        StreamManager(hlsRoot: dir.path, start: (_, __) => throw UnimplementedError());
    final a = Services(cfgs, cacheDir: dir.path, dataDir: dir.path, streams: mgr());
    await a.load();
    expect(a.activeId, 's1');
    await a.prefs.apply('favorites', ['x1'], true);
    expect(await a.switchTo('nope'), isFalse);
    expect(await a.switchTo('s2'), isTrue);
    expect(a.prefs.toJson()['favorites'], isEmpty);

    final b = Services(cfgs, cacheDir: dir.path, dataDir: dir.path, streams: mgr());
    await b.load();
    expect(b.activeId, 's2');
    await b.switchTo('s1');
    expect(b.prefs.toJson()['favorites'], ['x1']);
  });

  test('services added from the app are checked, saved privately and removable', () async {
    final dir = await Directory.systemTemp.createTemp('svc');
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await http.close(force: true);
      await dir.delete(recursive: true);
    });
    http.listen((r) {
      if (r.uri.path == '/ok.m3u') {
        r.response.write('#EXTM3U\n#EXTINF:-1 group-title="News",One\nhttp://127.0.0.1:1/one.ts\n');
      } else {
        r.response.statusCode = 404;
      }
      r.response.close();
    });
    final base = 'http://127.0.0.1:${http.port}';
    StreamManager mgr() =>
        StreamManager(hlsRoot: dir.path, start: (_, __) => throw UnimplementedError());
    const env = [SourceConfig(id: 's1', name: 'Env', playlistUrl: 'http://127.0.0.1:1/a.m3u')];
    final a = Services(env, cacheDir: dir.path, dataDir: dir.path, streams: mgr());
    await a.load();

    expect((await a.add(name: '', playlistUrl: '$base/ok.m3u')).$2, isNotNull);
    expect((await a.add(name: 'Env', playlistUrl: '$base/ok.m3u')).$2, contains('already'));
    expect((await a.add(name: 'X', xtreamServer: 'h', xtreamUser: 'u')).$2, isNotNull);
    expect((await a.add(name: 'X', playlistUrl: 'ftp://h/a.m3u')).$2, isNotNull);
    final bad = await a.add(name: 'Broken', playlistUrl: '$base/missing.m3u');
    expect(bad.$1, isNull);
    expect(bad.$2, startsWith('Could not load'));
    expect(bad.$2, isNot(contains('<stream>')));

    final (id, err) = await a.add(name: 'New one', playlistUrl: '$base/ok.m3u');
    expect(err, isNull);
    expect(a.list.last, {'id': id, 'name': 'New one', 'custom': true});
    if (!Platform.isWindows) {
      final mode = (await File('${dir.path}/services.json').stat()).modeString();
      expect(mode, 'rw-------');
    }
    await a.switchTo(id!);
    expect(a.catalog.library!.channels.single.name, 'One');

    // Survives a restart.
    final b = Services(env, cacheDir: dir.path, dataDir: dir.path, streams: mgr());
    await b.load();
    expect(b.activeId, id);
    expect(await b.remove('s1'), contains("can't be removed"));
    expect(await b.remove(id), isNull);
    expect(b.activeId, 's1');
    expect(b.list.map((s) => s['id']), ['s1']);
  });
}
