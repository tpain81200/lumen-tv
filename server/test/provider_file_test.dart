import 'dart:async';
import 'dart:io';

import 'package:lumen_core/models.dart';
import 'package:lumen_server/provider_file.dart';
import 'package:lumen_server/streams.dart';
import 'package:test/test.dart';

const a = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

/// Allows one connection, and only notices that it closed after [lag].
class _StrictProvider {
  final List<int> file;
  static const lag = Duration(milliseconds: 300);
  late final HttpServer _server;
  int open = 0, maxOpen = 0, refused = 0, served = 0;

  /// Refuse everything with this status.
  int? always;

  /// Cut the next downloads off after this many bytes.
  final List<int> cutAfter = [];

  _StrictProvider(this.file);

  String get url => 'http://127.0.0.1:${_server.port}/movie/user/secret/1.mp4';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((req) async {
      final res = req.response;
      if (always != null || open > 0) {
        refused++;
        res.statusCode = always ?? 403;
        await res.close();
        return;
      }
      open++;
      served++;
      if (open > maxOpen) maxOpen = open;
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(req.headers.value('range') ?? '');
      final from = m == null ? 0 : int.parse(m.group(1)!);
      final end = m == null || m.group(2)!.isEmpty ? file.length : int.parse(m.group(2)!) + 1;
      final cut = cutAfter.isEmpty ? null : cutAfter.removeAt(0);
      final size = end - from;
      final sock = await res.detachSocket(writeHeaders: false);
      unawaited(sock.drain<void>().catchError((_) {}));
      try {
        sock.write('HTTP/1.1 ${m == null ? 200 : 206} OK\r\nContent-Length: $size\r\n'
            '${m == null ? '' : 'Content-Range: bytes $from-${end - 1}/${file.length}\r\n'}'
            'Connection: close\r\n\r\n');
        final stop = cut == null || cut > size ? end : from + cut;
        for (var i = from; i < stop; i += 65536) {
          sock.add(file.sublist(i, i + 65536 > stop ? stop : i + 65536));
          await sock.flush();
        }
        await sock.close();
      } catch (_) {}
      sock.destroy();
      await Future<void>.delayed(lag);
      open--;
    });
  }

  Future<void> stop() => _server.close(force: true);
}

void main() {
  const fast = [
    Duration(milliseconds: 100),
    Duration(milliseconds: 200),
    Duration(milliseconds: 400),
    Duration(milliseconds: 800),
  ];
  final data = List<int>.generate(3000000, (i) => (i * 7 + i ~/ 256) % 256);
  late _StrictProvider p;

  Future<_StrictProvider> provider(List<int> file) async {
    final s = _StrictProvider(file);
    await s.start();
    addTearDown(s.stop);
    return s;
  }

  setUp(() async => p = await provider(data));

  Future<List<int>> read(ProviderFile f, [String? range]) async {
    final r = await f.open(range, contentType: 'video/mp4');
    expect(r.statusCode, range == null ? 200 : 206);
    return [for (final d in await r.read().toList()) ...d];
  }

  test('skipping closes the old connection and waits out the refusal', () async {
    final f = ProviderFile(p.url, 'M', retryDelays: fast);
    final first = await f.open(null, contentType: 'video/mp4');
    final got = Completer<void>();
    first.read().listen((_) {
      if (!got.isCompleted) got.complete();
    }, onError: (_) {});
    await got.future;
    expect(await read(f, 'bytes=2000000-'), data.sublist(2000000));
    expect(p.maxOpen, 1);
    f.close();
  });

  test('starting another title right after one stopped works', () async {
    final f = ProviderFile(p.url, 'M', retryDelays: fast);
    await read(f, 'bytes=0-99');
    f.close();
    expect((await read(ProviderFile(p.url, 'N', retryDelays: fast), 'bytes=5-9')), data.sublist(5, 10));
    expect(p.refused, greaterThan(0));
  });

  test('a download that is cut off carries on from the same byte', () async {
    p.cutAfter.addAll([100000, 700000]);
    expect(await read(ProviderFile(p.url, 'M', retryDelays: fast)), data);
    expect(p.served, 3);
  });

  test('the start and end are remembered: reading them again needs no connection', () async {
    final f = ProviderFile(p.url, 'M', retryDelays: fast);
    expect(await read(f, 'bytes=0-499999'), data.sublist(0, 500000));
    expect(await read(f, 'bytes=2500000-'), data.sublist(2500000));
    final before = p.served;
    expect(await read(f, 'bytes=100-2000'), data.sublist(100, 2001));
    expect(await read(f, 'bytes=2600000-'), data.sublist(2600000));
    expect(await read(f, 'bytes=2999999-2999999'), data.sublist(2999999));
    expect(p.served, before);
    expect(await read(f), data); // beyond what is remembered it connects
    expect(p.served, before + 1);
  });

  test('a real refusal is reported in plain words, without the address', () async {
    p.always = 403;
    final f = ProviderFile(p.url, 'M', retryDelays: fast);
    final r = await f.open(null, contentType: 'video/mp4');
    expect(r.statusCode, 502);
    expect(f.problem, contains('one stream at a time'));
    expect(f.problem, isNot(contains('secret')));
    expect(p.refused, fast.length + 1);
  });

  test('a missing file fails at once', () async {
    p.always = 404;
    final f = ProviderFile(p.url, 'M', retryDelays: fast);
    await f.open(null, contentType: 'video/mp4');
    expect(p.refused, 1);
  });

  group('with ffmpeg', () {
    late Directory dir;
    late StreamManager m;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('relay');
      m = StreamManager(
          hlsRoot: '${dir.path}/hls', start: (_, __) => throw 'unused', vodRetryDelays: fast);
    });
    tearDown(() async {
      await m.shutdown();
      await dir.delete(recursive: true);
    });

    Channel item(String url) => Channel(id: 'vod:movie:1', number: 0, name: 'M', url: url, categoryId: '');

    test('playing, then skipping again and again, always starts', () async {
      // Smaller than the test film, as it is for a real one.
      final (start, tail) = (FileEnds.maxStart, FileEnds.maxTail);
      FileEnds.maxStart = FileEnds.maxTail = 256 << 10;
      addTearDown(() {
        FileEnds.maxStart = start;
        FileEnds.maxTail = tail;
      });
      // An mp4 with its index at the end: ffmpeg has to jump around in it.
      final made = await Process.run('ffmpeg', [
        '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=320x180:r=10:d=120', //
        '-f', 'lavfi', '-i', 'sine=d=120', '-g', '20', '-pix_fmt', 'yuv420p', '${dir.path}/m.mp4'
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
      final strict = await provider(await File('${dir.path}/m.mp4').readAsBytes());
      var before = 0;
      for (final at in [0, 60, 20, 90]) {
        before = strict.served;
        final r = await m.watchVod(item(strict.url), a, start: ffmpegVodStarter('ffmpeg', at));
        expect(r, isA<WatchOk>(), reason: 'from $at s: ${r is WatchFailed ? r.message : ''}');
      }
      expect(strict.served - before, 1, reason: 'a skip needs one connection');
      expect(strict.maxOpen, 1);
      expect(strict.refused, greaterThan(0), reason: 'the refusals happened, and were waited out');
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('leaving while a movie waits to start doesn\'t hold up what comes next', () async {
      final strict = await provider(data);
      strict.always = 403;
      final slow = StreamManager(hlsRoot: '${dir.path}/hls3', start: (_, __) => throw 'unused');
      addTearDown(slow.shutdown);
      final waiting = slow.watchVod(item(strict.url), a, start: ffmpegVodStarter('ffmpeg', 0));
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final t = Stopwatch()..start();
      await slow.leave(a);
      expect(t.elapsedMilliseconds, lessThan(1500));
      expect(await waiting, isA<WatchFailed>());
      expect(slow.status(), isNull);
    });
  }, skip: _hasFfmpeg() ? false : 'ffmpeg is not installed');
}

bool _hasFfmpeg() {
  try {
    return Process.runSync('ffmpeg', ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}
