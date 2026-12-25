import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:lumen_core/models.dart';
import 'package:lumen_core/sources/net.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as io;

import 'catalog.dart' show log;
import 'provider_file.dart';

sealed class WatchResult {}

class WatchOk extends WatchResult {
  final String sessionId;
  WatchOk(this.sessionId);
}

class WatchBusy extends WatchResult {
  final Channel channel;
  final int viewers;
  WatchBusy(this.channel, this.viewers);
}

class WatchFailed extends WatchResult {
  final String message;
  WatchFailed(this.message);
}

/// Starts the converter for one channel. Swappable so tests don't need ffmpeg.
typedef StartProcess = Future<Process> Function(Channel channel, Directory dir);

/// One provider stream: a live channel (converted to HLS and shared by
/// everyone on that channel), or a movie/episode for one viewer, either
/// passed straight through ([proxyUrl], for the apps, which can seek in the
/// file themselves) or converted to HLS from a start time (for browsers).
class StreamSession {
  final String id;
  final Channel channel;
  final Directory dir;
  final Process? process;

  /// Movies and episodes: never shared, and kept while their viewer pings.
  final bool vod;

  /// Movies and episodes: the file at the provider. The app's requests are
  /// answered from it, or the converter reads it.
  final ProviderFile? file;

  final Map<String, DateTime> viewers = {};
  final List<String> _errTail = [];

  bool ended = false;

  /// A converted movie that hasn't produced anything to play yet.
  bool starting = false;

  /// A movie's converter finished the whole file (the segments stay).
  bool complete = false;

  /// Browser movies: the newest segment the viewer fetched, and whether the
  /// converter is paused for being too far ahead of it.
  int lastSegment = -1;
  bool paused = false;
  DateTime lastViewerAt = DateTime.now();

  StreamSession(this.id, this.channel, this.dir, this.process, {this.vod = false, this.file}) {
    final p = process;
    if (p == null) return;
    p.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      _errTail.add(redactUrls(line, channel.url));
      if (_errTail.length > 8) _errTail.removeAt(0);
    });
    p.stdout.drain<void>();
    p.exitCode.then((code) {
      // Stopped before it began, ffmpeg also exits with 0: that isn't a finished movie.
      if (vod && code == 0 && playlist.existsSync()) {
        complete = true;
        return;
      }
      ended = true;
      log('stream ${channel.name} ended (exit $code)${_errTail.isEmpty ? '' : ': ${_errTail.last}'}');
    });
  }

  String get errorText => file?.problem ?? (_errTail.isEmpty ? 'The stream stopped.' : _errTail.join('\n'));

  /// A movie's converter may be waiting for data and slow to stop when asked
  /// nicely; nothing it wrote is kept, so it doesn't have to be.
  ProcessSignal get stopSignal => vod ? ProcessSignal.sigkill : ProcessSignal.sigterm;

  File get playlist => File('${dir.path}/index.m3u8');

  Future<bool> playlistReady() async {
    if (process == null) return true; // passed straight through
    if (!await playlist.exists()) return false;
    final text = await playlist.readAsString();
    return text.contains('.ts');
  }
}

/// One provider stream at a time (the account allows one connection).
/// Viewers on the same channel share it; a different channel is refused while
/// anyone else is still watching. Viewers count as gone after [viewerTimeout]
/// without fetching the playlist, and the stream stops when nobody is left.
class StreamManager {
  final String hlsRoot;
  final StartProcess start;
  final Duration viewerTimeout;
  final Duration readyTimeout;

  /// Movies may first have to wait for the provider to free the connection.
  final Duration vodReadyTimeout;
  final List<Duration> vodRetryDelays;
  final DateTime Function() now;
  StreamSession? current;
  Future<void> _lock = Future.value();
  Timer? _sweeper;

  /// The index of the movie watched last, so skipping in it is quick.
  FileEnds? _ends;

  StreamManager({
    required this.hlsRoot,
    required this.start,
    this.viewerTimeout = const Duration(seconds: 25),
    this.readyTimeout = const Duration(seconds: 25),
    this.vodReadyTimeout = const Duration(seconds: 45),
    this.vodRetryDelays = ProviderFile.defaultRetryDelays,
    this.maxAhead = 30,
    DateTime Function()? clock,
  }) : now = clock ?? DateTime.now;

  Timer? _pacer;

  void startSweeper() {
    _sweeper ??= Timer.periodic(const Duration(seconds: 5), (_) => sweep());
    _pacer ??= Timer.periodic(const Duration(seconds: 2), (_) => pace());
  }

  Future<T> _locked<T>(Future<T> Function() f) {
    final run = _lock.then((_) => f());
    _lock = run.then((_) {}, onError: (_) {});
    return run;
  }

  void _prune(StreamSession s) {
    final t = now();
    s.viewers.removeWhere((_, seen) => t.difference(seen) > viewerTimeout);
    if (s.viewers.isNotEmpty) s.lastViewerAt = t;
  }

  Future<void> sweep() => _locked(() async {
        final s = current;
        if (s == null) return;
        _prune(s);
        if (s.ended || (s.viewers.isEmpty && now().difference(s.lastViewerAt) > viewerTimeout)) {
          await _stop();
        }
      });

  /// [clientId] is moving on: if they alone are waiting for a movie to start,
  /// stop waiting for it, so what they do next isn't held up.
  void _giveUpStarting(String clientId) {
    final s = current;
    if (s == null || !s.starting || !s.viewers.containsKey(clientId) || s.viewers.length > 1) return;
    s.file?.close(readerLeaving: s.process != null);
    s.process?.kill(s.stopSignal);
  }

  Future<WatchResult> watch(Channel ch, String clientId) {
    _giveUpStarting(clientId);
    return _locked(() async {
        final s = current;
        if (s != null && !s.ended) {
          _prune(s);
          if (s.channel.id == ch.id && !s.vod) {
            s.viewers[clientId] = now();
            return _waitReady(s);
          }
          final others = s.viewers.keys.where((k) => k != clientId).length;
          if (others > 0) return WatchBusy(s.channel, others);
        }
        await _stop();
        return _start(ch, clientId);
      });
  }

  /// A movie or episode for [clientId] alone. [start] converts it (browsers,
  /// from a start time); without it the app's requests are passed straight
  /// to the provider. Refused while someone else is watching something.
  Future<WatchResult> watchVod(Channel item, String clientId, {StartProcess? start}) {
    _giveUpStarting(clientId);
    return _locked(() async {
        final s = current;
        if (s != null && !s.ended) {
          _prune(s);
          final others = s.viewers.keys.where((k) => k != clientId).length;
          if (others > 0) return WatchBusy(s.channel, others);
        }
        await _stop();
        final id = _randomId();
        final dir = Directory('$hlsRoot/$id');
        final file = ProviderFile(item.url, item.name,
            retryDelays: vodRetryDelays,
            ends: _ends = _ends?.url == item.url ? _ends : FileEnds(item.url));
        if (start == null) {
          final v = StreamSession(id, item, dir, null, vod: true, file: file);
          v.viewers[clientId] = now();
          current = v;
          log('playing ${item.name}');
          return WatchOk(id);
        }
        await dir.create(recursive: true);
        final Process proc;
        try {
          final from = Channel(
              id: item.id,
              number: item.number,
              name: item.name,
              url: await _relayUrl(id, file),
              categoryId: item.categoryId);
          proc = await start(from, dir);
        } catch (e) {
          file.close();
          _relayed = null;
          await _deleteDir(dir);
          return WatchFailed('Could not start: $e');
        }
        final v = StreamSession(id, item, dir, proc, vod: true, file: file)..starting = true;
        v.viewers[clientId] = now();
        current = v;
        log('playing ${item.name} (converted)');
        final r = await _waitReady(v, vodReadyTimeout);
        v.starting = false;
        if (r is WatchFailed) await _stop();
        return r;
      });
  }

  // The converter reads the movie from here instead of from the provider, so
  // it gets [ProviderFile]'s patience too. Only this machine can reach it,
  // and only by the session's random id.
  HttpServer? _relay;
  (String, ProviderFile)? _relayed;

  Future<String> _relayUrl(String id, ProviderFile file) async {
    final server = _relay ??= await io.serve((Request r) {
      final now = _relayed;
      if (now == null || r.url.path != now.$1) return Response(410);
      return now.$2.open(r.headers['range'], contentType: 'application/octet-stream');
    }, InternetAddress.loopbackIPv4, 0);
    _relayed = (id, file);
    return 'http://127.0.0.1:${server.port}/$id';
  }

  /// Keeps [clientId] counted as watching whatever is on (movie players
  /// ping while open, paused or not). False if they aren't on it any more.
  bool ping(String clientId) {
    final s = current;
    if (s == null || s.ended || !s.viewers.containsKey(clientId)) return false;
    s.viewers[clientId] = now();
    s.lastViewerAt = now();
    return true;
  }

  /// A browser fetched segment [n] of a converted movie.
  void segmentServed(String sessionId, int n) {
    final s = current;
    if (s != null && s.id == sessionId && n > s.lastSegment) s.lastSegment = n;
  }

  /// Converted movies: ffmpeg reads much faster than anyone watches. Delete
  /// what has been watched and pause ffmpeg when it is a few minutes ahead,
  /// so the stream never fills the server's memory.
  Future<void> pace() async {
    final s = current;
    final p = s?.process;
    if (s == null || p == null || !s.vod || s.ended) return;
    var newest = -1;
    try {
      await for (final e in s.dir.list()) {
        final m = _segRe.firstMatch(e.uri.pathSegments.last);
        if (m == null) continue;
        final n = int.parse(m.group(1)!);
        if (n > newest) newest = n;
        if (n < s.lastSegment - 6) {
          try {
            await e.delete();
          } catch (_) {}
        }
      }
    } catch (_) {
      return;
    }
    if (s.complete) return;
    final ahead = newest - (s.lastSegment < 0 ? 0 : s.lastSegment);
    if (!s.paused && ahead > maxAhead) {
      s.paused = p.kill(ProcessSignal.sigstop);
    } else if (s.paused && ahead < maxAhead * 2 ~/ 3) {
      p.kill(ProcessSignal.sigcont);
      s.paused = false;
    }
  }

  /// Segments a converted movie may run ahead of its viewer (6 s each).
  final int maxAhead;
  static final _segRe = RegExp(r'^seg_(\d{6})\.ts$');

  /// Marks [clientId] as still watching (called on every playlist fetch).
  bool touch(String sessionId, String clientId) {
    final s = current;
    if (s == null || s.id != sessionId) return false;
    s.viewers[clientId] = now();
    s.lastViewerAt = now();
    return true;
  }

  Future<void> leave(String clientId) {
    _giveUpStarting(clientId);
    return _locked(() async {
      final s = current;
      if (s == null) return;
      s.viewers.remove(clientId);
      if (s.viewers.isEmpty) await _stop();
    });
  }

  Directory? sessionDir(String sessionId) {
    final s = current;
    return (s != null && s.id == sessionId) ? s.dir : null;
  }

  Map<String, dynamic>? status() {
    final s = current;
    if (s == null || s.ended) return null;
    _prune(s);
    return {
      'channelId': s.channel.id,
      'viewers': s.viewers.length,
      if (s.vod) 'title': s.channel.name,
    };
  }

  Future<WatchResult> _start(Channel ch, String clientId) async {
    final id = _randomId();
    final dir = Directory('$hlsRoot/$id');
    await dir.create(recursive: true);
    final Process proc;
    try {
      proc = await start(ch, dir);
    } catch (e) {
      await _deleteDir(dir);
      return WatchFailed('Could not start the stream: $e');
    }
    final s = StreamSession(id, ch, dir, proc);
    s.viewers[clientId] = now();
    current = s;
    log('stream ${ch.name} started');
    final r = await _waitReady(s);
    if (r is WatchFailed) await _stop();
    return r;
  }

  Future<WatchResult> _waitReady(StreamSession s, [Duration? limit]) async {
    final wait = limit ?? readyTimeout;
    final deadline = DateTime.now().add(wait);
    while (DateTime.now().isBefore(deadline)) {
      if (await s.playlistReady()) return WatchOk(s.id);
      if (s.ended) return WatchFailed(s.errorText);
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return WatchFailed('${s.vod ? 'It' : 'The channel'} did not start within ${wait.inSeconds} seconds.');
  }

  Future<void> _stop() async {
    final s = current;
    if (s == null) return;
    current = null;
    s.file?.close(readerLeaving: s.process != null);
    final p = s.process;
    if (p != null && !s.ended && !s.complete) {
      if (s.paused) p.kill(ProcessSignal.sigcont);
      p.kill(s.stopSignal);
      await p.exitCode.timeout(const Duration(seconds: 5), onTimeout: () {
        p.kill(ProcessSignal.sigkill);
        return -9;
      });
    }
    await _deleteDir(s.dir);
  }

  /// Ends the current stream for everyone (e.g. the service was switched).
  /// Kills the converter first, so a channel that is still starting gives up
  /// at once instead of holding the queue for up to [readyTimeout].
  Future<void> stopAll() {
    final s = current;
    s?.file?.close(readerLeaving: s.process != null);
    if (s != null && !s.ended && !s.complete) {
      if (s.paused) s.process?.kill(ProcessSignal.sigcont);
      s.process?.kill(s.stopSignal);
    }
    return _locked(_stop);
  }

  Future<void> shutdown() async {
    _sweeper?.cancel();
    _pacer?.cancel();
    await _locked(_stop);
    await _relay?.close(force: true);
  }

  static Future<void> _deleteDir(Directory d) async {
    try {
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }

  static String _randomId() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
}

/// ffmpeg: copy the video as-is, convert audio to AAC (browsers can't play
/// AC-3/MP2), drop subtitles, and write a rolling HLS playlist.
StartProcess ffmpegStarter(String ffmpeg) => (Channel ch, Directory dir) {
      final isHttp = ch.url.startsWith('http://') || ch.url.startsWith('https://');
      return Process.start(ffmpeg, [
        '-hide_banner', '-loglevel', 'error', '-nostdin',
        if (isHttp) ...[
          '-user_agent', userAgent,
          '-reconnect', '1', '-reconnect_streamed', '1',
          '-reconnect_on_network_error', '1', '-reconnect_delay_max', '5',
        ],
        '-fflags', '+genpts+discardcorrupt',
        '-i', ch.url,
        '-map', '0:v:0?', '-map', '0:a:0?',
        '-c:v', 'copy',
        '-c:a', 'aac', '-b:a', '160k', '-ac', '2',
        '-sn', '-dn',
        '-f', 'hls',
        '-hls_time', '4',
        '-hls_list_size', '8',
        '-hls_flags', 'delete_segments+omit_endlist+temp_file',
        '-hls_segment_filename', '${dir.path}/seg_%06d.ts',
        '${dir.path}/index.m3u8',
      ]);
    };

/// Browsers: a movie or episode from [startSecs], video as-is, audio to AAC,
/// written as one growing HLS playlist (see [StreamManager.pace]). It reads the
/// file through the server itself, which deals with the provider.
StartProcess ffmpegVodStarter(String ffmpeg, int startSecs) => (Channel item, Directory dir) =>
    Process.start(ffmpeg, [
      '-hide_banner', '-loglevel', 'error', '-nostdin',
      if (startSecs > 0) ...['-ss', '$startSecs'],
      '-i', item.url,
      '-map', '0:v:0?', '-map', '0:a:0?',
      '-c:v', 'copy',
      '-c:a', 'aac', '-b:a', '192k', '-ac', '2',
      '-sn', '-dn',
      '-f', 'hls',
      '-hls_time', '6',
      '-hls_list_size', '0',
      '-hls_playlist_type', 'event',
      '-hls_flags', 'temp_file',
      '-hls_segment_filename', '${dir.path}/seg_%06d.ts',
      '${dir.path}/index.m3u8',
    ]);

final _urlRe = RegExp(r'[a-zA-Z][a-zA-Z0-9+.-]*://\S+');

/// ffmpeg errors quote the stream address, which can contain the provider
/// login; never let it reach logs or the browser.
String redactUrls(String line, String streamUrl) =>
    (streamUrl.isEmpty ? line : line.replaceAll(streamUrl, '<stream>')).replaceAll(_urlRe, '<url>');
