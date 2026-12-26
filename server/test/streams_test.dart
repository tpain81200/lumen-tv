import 'dart:io';

import 'package:lumen_core/models.dart';
import 'package:lumen_server/streams.dart';
import 'package:test/test.dart';

Channel ch(String id) => Channel(id: id, number: 1, name: 'Ch $id', url: 'x', categoryId: 'c');
const a = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', b = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

void main() {
  late Directory root;
  late DateTime t;
  late List<String> started;
  late StreamManager m;

  // Stand-in for ffmpeg: writes a playlist, then keeps running.
  Future<Process> fake(Channel c, Directory dir) {
    started.add(c.id);
    return Process.start('sh', ['-c', 'printf "#EXTM3U\\nseg_000001.ts\\n" > "${dir.path}/index.m3u8"; exec sleep 600']);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lumen-test');
    t = DateTime.now();
    started = [];
    m = StreamManager(hlsRoot: root.path, start: fake, clock: () => t);
  });
  tearDown(() async {
    await m.shutdown();
    await root.delete(recursive: true);
  });

  test('second viewer on the same channel shares the one stream', () async {
    final r1 = await m.watch(ch('1'), a);
    final r2 = await m.watch(ch('1'), b);
    expect(r1, isA<WatchOk>());
    expect(r2, isA<WatchOk>());
    expect((r1 as WatchOk).sessionId, (r2 as WatchOk).sessionId);
    expect(started, ['1']);
    expect(m.status()!['viewers'], 2);
  });

  test('a different channel is refused while someone else watches', () async {
    await m.watch(ch('1'), a);
    final r = await m.watch(ch('2'), b);
    expect(r, isA<WatchBusy>());
    expect((r as WatchBusy).channel.id, '1');
    expect(started, ['1']);
  });

  test('the only viewer can change channel', () async {
    await m.watch(ch('1'), a);
    final r = await m.watch(ch('2'), a);
    expect(r, isA<WatchOk>());
    expect(started, ['1', '2']);
    expect(m.status()!['channelId'], '2');
  });

  test('a viewer who stopped fetching no longer blocks others, and the old dir is removed', () async {
    final r1 = await m.watch(ch('1'), a) as WatchOk;
    final dir1 = m.sessionDir(r1.sessionId)!;
    t = t.add(const Duration(seconds: 30));
    final r = await m.watch(ch('2'), b);
    expect(r, isA<WatchOk>());
    expect(await dir1.exists(), isFalse);
  });

  test('touch keeps a viewer alive; leaving stops the stream when nobody is left', () async {
    final r1 = await m.watch(ch('1'), a) as WatchOk;
    t = t.add(const Duration(seconds: 20));
    expect(m.touch(r1.sessionId, a), isTrue);
    t = t.add(const Duration(seconds: 20));
    expect(await m.watch(ch('2'), b), isA<WatchBusy>());
    await m.leave(a);
    expect(m.status(), isNull);
    expect(m.sessionDir(r1.sessionId), isNull);
  });

  test('idle stream is stopped by the sweeper', () async {
    await m.watch(ch('1'), a);
    t = t.add(const Duration(seconds: 60));
    await m.sweep();
    expect(m.status(), isNull);
  });

  test('provider URLs never appear in error text', () {
    const url = 'http://host.example:8080/live/myuser/mypass/123.ts';
    expect(redactUrls('$url: Server returned 403 Forbidden', url), '<stream>: Server returned 403 Forbidden');
    expect(redactUrls('Opening https://cdn.x/a?token=abc failed', url), 'Opening <url> failed');
  });

  test('a converter that dies early reports a failure', () async {
    final m2 = StreamManager(
      hlsRoot: root.path,
      start: (c, d) => Process.start('sh', ['-c', 'echo "Server returned 403 Forbidden" >&2; exit 1']),
      liveRetryDelays: const [Duration(milliseconds: 10)],
    );
    final r = await m2.watch(ch('1'), a);
    expect(r, isA<WatchFailed>());
    expect((r as WatchFailed).message, contains('403'));
    await m2.shutdown();
  });

  Future<Process> refuse(String why) =>
      Process.start('sh', ['-c', 'echo "$why" >&2; exit 1']);

  test('a channel refused while the provider is busy is tried again', () async {
    var tries = 0;
    final m2 = StreamManager(
      hlsRoot: root.path,
      start: (c, d) => ++tries < 3 ? refuse('Server returned 403 Forbidden (access denied)') : fake(c, d),
      liveRetryDelays: List.filled(4, const Duration(milliseconds: 10)),
    );
    expect(await m2.watch(ch('1'), a), isA<WatchOk>());
    expect(tries, 3);
    await m2.shutdown();
  });

  test('a channel that is simply broken is not tried again', () async {
    var tries = 0;
    final m2 = StreamManager(
      hlsRoot: root.path,
      start: (c, d) {
        tries++;
        return refuse('Server returned 404 Not Found');
      },
      liveRetryDelays: const [Duration(milliseconds: 10)],
    );
    expect(await m2.watch(ch('1'), a), isA<WatchFailed>());
    expect(tries, 1);
    await m2.shutdown();
  });

  test('choosing another channel does not wait for a refused one', () async {
    final m2 = StreamManager(
      hlsRoot: root.path,
      start: (c, d) => c.id == '1' ? refuse('Server returned 403 Forbidden') : fake(c, d),
      liveRetryDelays: const [Duration(seconds: 20)],
    );
    final clock = Stopwatch()..start();
    final first = m2.watch(ch('1'), a);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(await m2.watch(ch('2'), a), isA<WatchOk>());
    expect(await first, isA<WatchFailed>());
    expect(clock.elapsed, lessThan(const Duration(seconds: 8)));
    await m2.shutdown();
  });

  test('live rewind: oldest segments go once over the limit, and leave the playlist', () async {
    final m2 = StreamManager(hlsRoot: root.path, start: fake, clock: () => t, rewindBytes: 1000);
    final r = await m2.watch(ch('1'), a) as WatchOk;
    final dir = m2.sessionDir(r.sessionId)!;
    String seg(int i) => 'seg_${'$i'.padLeft(6, '0')}.ts';
    for (var i = 0; i < 20; i++) {
      await File('${dir.path}/${seg(i)}').writeAsBytes(List.filled(100, 0));
    }
    await m2.pace();
    expect(File('${dir.path}/${seg(9)}').existsSync(), isFalse);
    expect(File('${dir.path}/${seg(10)}').existsSync(), isTrue);
    final text = [
      '#EXTM3U', '#EXT-X-VERSION:3', '#EXT-X-TARGETDURATION:4', '#EXT-X-MEDIA-SEQUENCE:0',
      for (var i = 0; i < 20; i++) ...['#EXTINF:4.000000,', seg(i)],
      '',
    ].join('\n');
    final out = m2.playlistFor(r.sessionId, text);
    expect(out, startsWith('#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:10\n#EXTINF'));
    expect(out, isNot(contains(seg(9))));
    expect('#EXTINF'.allMatches(out).length, 10);
    // An app that wants to start at a certain segment.
    final from = m2.playlistFor(r.sessionId, text, from: 17);
    expect(from, contains('#EXT-X-MEDIA-SEQUENCE:17\n#EXTINF:4.000000,\n${seg(17)}'));
    expect('#EXTINF'.allMatches(from).length, 3);
    // Going back: the list also ends that far behind live, and grows with it.
    List<String> segs(String t) =>
        [for (final x in RegExp(r'seg_0*(\d+)\.ts').allMatches(t)) x.group(1)!];
    final all = [for (final x in segs(text)) int.parse(x)];
    final back = m2.playlistFor(r.sessionId, text, from: all.last - 6, hold: 5);
    expect(segs(back), ['${all.last - 6}', '${all.last - 5}']);
    expect(back, contains('#EXT-X-MEDIA-SEQUENCE:${all.last - 6}'));
    final later = '$text#EXTINF:4,\nseg_${'${all.last + 1}'.padLeft(6, '0')}.ts\n';
    expect(segs(m2.playlistFor(r.sessionId, later, from: all.last - 6, hold: 5)).length, 3);
    expect(segs(m2.playlistFor(r.sessionId, text, from: all.last - 1, hold: 50)).length, 2);
    expect(m2.playlistFor(r.sessionId, text, from: 99), text);
    await m2.shutdown();
  });
}
