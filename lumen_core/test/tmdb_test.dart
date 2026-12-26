import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lumen_core/vod.dart';
import 'package:lumen_core/now/tmdb.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer fake;
  final seen = <String>[];

  setUp(() async {
    seen.clear();
    fake = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    fake.listen((req) async {
      seen.add('${req.uri.path} key=${req.uri.queryParameters['api_key']} '
          'auth=${req.headers.value('authorization')}');
      final page = int.parse(req.uri.queryParameters['page'] ?? '1');
      final tv = req.uri.path.contains('/tv');
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'page': page,
        'total_pages': 2,
        'results': [
          {
            'id': page * 10 + (tv ? 1 : 0),
            tv ? 'name' : 'title': tv ? 'Show $page' : 'Film $page',
            tv ? 'first_air_date' : 'release_date': '2024-05-01',
            'popularity': 50.0,
            'vote_count': 1000 * page,
            'vote_average': 7.5,
          }
        ],
      }));
      await req.response.close();
    });
  });

  tearDown(() => fake.close(force: true));

  test('loads popular, trending and most-rated lists for movies and series', () async {
    final t = Tmdb('0123456789abcdef0123456789abcdef',
        base: Uri.parse('http://127.0.0.1:${fake.port}/3/'));
    expect(await t.refresh(), isTrue);
    expect(t.titles(VodKind.movie).map((x) => x.title).toSet(), {'Film 1', 'Film 2'});
    expect(t.titles(VodKind.series).map((x) => x.title).toSet(), {'Show 1', 'Show 2'});
    expect(t.stale, isFalse);
    // Each list stops at its last page.
    expect(seen.where((s) => s.startsWith('/3/movie/popular')).length, 2);
    expect(seen.where((s) => s.startsWith('/3/discover/tv')).length, 2);
    expect(seen.first, contains('key=0123456789abcdef0123456789abcdef'));
  });

  test('a read access token goes in the Authorization header, not the address', () async {
    final t =
        Tmdb('eyJhbGciOiJIUzI1NiJ9.e30.x', base: Uri.parse('http://127.0.0.1:${fake.port}/3/'));
    await t.refresh();
    expect(seen.first, contains('key=null'));
    expect(seen.first, contains('auth=Bearer eyJ'));
  });

  test('a failure keeps going, and the key never reaches the log', () async {
    final lines = <String>[];
    final t = Tmdb('secretsecretsecretsecretsecret00', base: Uri.parse('http://127.0.0.1:1/3/'));
    final ok = await runZoned(() => t.refresh(),
        zoneSpecification: ZoneSpecification(print: (_, __, ___, line) => lines.add(line)));
    expect(ok, isFalse);
    expect(t.stale, isTrue);
    expect(describeTmdbError(Exception('http://x/?api_key=secret')), isNot(contains('secret')));
  });
}
