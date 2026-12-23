import 'dart:io';

import 'package:lumen_core/models.dart';
import 'package:lumen_core/sources/source.dart';
import 'package:lumen_server/catalog.dart';
import 'package:test/test.dart';

/// Fails [failures] times (as when the VPN isn't up yet), then loads.
class _Flaky implements PlaylistSource {
  int failures;
  final String? guide;
  int loads = 0, running = 0, maxRunning = 0;
  _Flaky(this.failures, {this.guide});

  @override
  Future<Library> load() async {
    loads++;
    running++;
    if (running > maxRunning) maxRunning = running;
    await Future<void>.delayed(const Duration(milliseconds: 10));
    running--;
    if (failures-- > 0) throw const SocketException('not ready');
    return Library(const [
      Category('g', 'News')
    ], const [
      Channel(id: '1', number: 1, name: 'One', url: 'http://x/1', categoryId: 'g', epgId: 'one'),
    ]);
  }

  @override
  String? guideUrl(Library lib) => guide;
  @override
  Future<List<Programme>> guideFor(Channel channel) async => const [];
  @override
  String get label => 'flaky';
  @override
  Map<String, dynamic> toJson() => const {};
}

void main() {
  const fast = [Duration(milliseconds: 20), Duration(milliseconds: 40)];

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 300 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok(), isTrue);
  }

  test('a failed first load is retried until it works, one load at a time', () async {
    final src = _Flaky(3);
    final c = Catalog(src, cacheDir: '/tmp', retryWhile: () => true, retryDelays: fast);
    await c.refresh();
    expect(c.error, startsWith('Could not reach the server'));
    expect(c.library, isNull);
    await Future.wait([c.refresh(), c.refresh()]); // someone pressing reload meanwhile
    await until(() => c.library != null);
    expect(c.error, isNull);
    expect(c.library!.channels, hasLength(1));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(src.loads, 4, reason: 'no more retries after success');
    expect(src.maxRunning, 1);
  });

  test('no retries for a service that is not being watched', () async {
    var active = true;
    final src = _Flaky(100);
    final c = Catalog(src, cacheDir: '/tmp', retryWhile: () => active, retryDelays: fast);
    await c.refresh();
    active = false;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(src.loads, 1);

    final trial = _Flaky(100);
    await Catalog(trial, cacheDir: '/tmp', retryDelays: fast).refresh();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(trial.loads, 1);
  });

  test('a failed guide is retried without loading the channels again', () async {
    var hits = 0;
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => http.close(force: true));
    http.listen((r) {
      if (++hits < 3) {
        r.response.statusCode = 503;
      } else {
        r.response.write('<tv></tv>');
      }
      r.response.close();
    });
    final src = _Flaky(0, guide: 'http://127.0.0.1:${http.port}/guide.xml');
    final c = Catalog(src, cacheDir: '/tmp', retryWhile: () => true, guideRetryDelays: fast);
    await c.refresh();
    await until(() => c.guideError != null);
    await until(() => hits == 3 && !c.guideLoading);
    expect(c.guideError, isNull);
    expect(src.loads, 1);
  });
}
