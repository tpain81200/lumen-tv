import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:lumen_core/models.dart';
import 'package:lumen_core/sources/net.dart';

import 'catalog.dart' show log;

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

class StreamSession {
  final String id;
  final Channel channel;
  final Directory dir;
  final Process process;
  final Map<String, DateTime> viewers = {};
  final List<String> _errTail = [];
  bool ended = false;
  DateTime lastViewerAt = DateTime.now();

  StreamSession(this.id, this.channel, this.dir, this.process) {
    process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      _errTail.add(redactUrls(line, channel.url));
      if (_errTail.length > 8) _errTail.removeAt(0);
    });
    process.stdout.drain<void>();
    process.exitCode.then((code) {
      ended = true;
      log('stream ${channel.name} ended (exit $code)${_errTail.isEmpty ? '' : ': ${_errTail.last}'}');
    });
  }

  String get errorText => _errTail.isEmpty ? 'The stream stopped.' : _errTail.join('\n');

  File get playlist => File('${dir.path}/index.m3u8');

  Future<bool> playlistReady() async {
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
  final DateTime Function() now;
  StreamSession? current;
  Future<void> _lock = Future.value();
  Timer? _sweeper;

  StreamManager({
    required this.hlsRoot,
    required this.start,
    this.viewerTimeout = const Duration(seconds: 25),
    this.readyTimeout = const Duration(seconds: 25),
    DateTime Function()? clock,
  }) : now = clock ?? DateTime.now;

  void startSweeper() {
    _sweeper ??= Timer.periodic(const Duration(seconds: 5), (_) => sweep());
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

  Future<WatchResult> watch(Channel ch, String clientId) => _locked(() async {
        final s = current;
        if (s != null && !s.ended) {
          _prune(s);
          if (s.channel.id == ch.id) {
            s.viewers[clientId] = now();
            return _waitReady(s);
          }
          final others = s.viewers.keys.where((k) => k != clientId).length;
          if (others > 0) return WatchBusy(s.channel, others);
        }
        await _stop();
        return _start(ch, clientId);
      });

  /// Marks [clientId] as still watching (called on every playlist fetch).
  bool touch(String sessionId, String clientId) {
    final s = current;
    if (s == null || s.id != sessionId) return false;
    s.viewers[clientId] = now();
    s.lastViewerAt = now();
    return true;
  }

  Future<void> leave(String clientId) => _locked(() async {
        final s = current;
        if (s == null) return;
        s.viewers.remove(clientId);
        if (s.viewers.isEmpty) await _stop();
      });

  Directory? sessionDir(String sessionId) {
    final s = current;
    return (s != null && s.id == sessionId) ? s.dir : null;
  }

  Map<String, dynamic>? status() {
    final s = current;
    if (s == null || s.ended) return null;
    _prune(s);
    return {'channelId': s.channel.id, 'viewers': s.viewers.length};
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

  Future<WatchResult> _waitReady(StreamSession s) async {
    final deadline = DateTime.now().add(readyTimeout);
    while (DateTime.now().isBefore(deadline)) {
      if (await s.playlistReady()) return WatchOk(s.id);
      if (s.ended) return WatchFailed(s.errorText);
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return WatchFailed('The channel did not start within ${readyTimeout.inSeconds} seconds.');
  }

  Future<void> _stop() async {
    final s = current;
    if (s == null) return;
    current = null;
    if (!s.ended) {
      s.process.kill(ProcessSignal.sigterm);
      await s.process.exitCode.timeout(const Duration(seconds: 5), onTimeout: () {
        s.process.kill(ProcessSignal.sigkill);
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
    if (s != null && !s.ended) s.process.kill(ProcessSignal.sigterm);
    return _locked(_stop);
  }

  Future<void> shutdown() async {
    _sweeper?.cancel();
    await _locked(_stop);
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

final _urlRe = RegExp(r'[a-zA-Z][a-zA-Z0-9+.-]*://\S+');

/// ffmpeg errors quote the stream address, which can contain the provider
/// login; never let it reach logs or the browser.
String redactUrls(String line, String streamUrl) =>
    (streamUrl.isEmpty ? line : line.replaceAll(streamUrl, '<stream>')).replaceAll(_urlRe, '<url>');
