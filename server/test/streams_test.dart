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
    );
    final r = await m2.watch(ch('1'), a);
    expect(r, isA<WatchFailed>());
    expect((r as WatchFailed).message, contains('403'));
    await m2.shutdown();
  });
}
