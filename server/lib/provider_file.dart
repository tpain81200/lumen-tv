import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:lumen_core/sources/net.dart' show userAgent;
import 'package:shelf/shelf.dart';

import 'catalog.dart' show log;

/// One movie or episode file at the provider, read over a single connection.
///
/// Accounts allow one connection, and providers take a while to notice that
/// one has closed: skipping or starting another title gets refused (403) for
/// some seconds although nothing is wrong. So a new request first closes the
/// one before it, a refusal is tried again for a while before anyone hears of
/// it, and a download that is cut short carries on from the same byte. The
/// file's index is kept ([FileEnds]), so skipping needs only one connection.
class ProviderFile {
  final String url;
  final String name;
  final List<Duration> retryDelays;
  final FileEnds ends;

  /// Without data for this long (while someone is reading), reconnect.
  final Duration stallTimeout;

  _Pull? _active;
  bool _closed = false;

  /// Why the last request failed, for the viewer.
  String? problem;

  static const defaultRetryDelays = [
    Duration(milliseconds: 400),
    Duration(milliseconds: 600),
    Duration(milliseconds: 800),
    Duration(seconds: 1),
    Duration(seconds: 1),
    Duration(milliseconds: 1500),
    Duration(milliseconds: 1500),
    Duration(seconds: 2),
    Duration(seconds: 2),
    Duration(seconds: 3),
    Duration(seconds: 3),
  ];

  /// "Busy" or passing trouble; anything else (404…) is final.
  static const _tryAgain = {403, 408, 429, 458, 500, 502, 503, 504, 509};

  ProviderFile(this.url, this.name,
      {this.retryDelays = defaultRetryDelays,
      this.stallTimeout = const Duration(seconds: 25),
      FileEnds? ends})
      : ends = ends ?? FileEnds(url);

  /// Frees the provider's connection. With [readerLeaving] the reader (a
  /// converter being stopped) hangs up by itself, rather than being cut short.
  void close({bool readerLeaving = false}) {
    _closed = true;
    readerLeaving ? _active?.replace() : _active?.cancel();
    _active = null;
  }

  Future<Response> open(String? range, {required String contentType, void Function()? onData}) async {
    if (_closed) return Response(410, body: 'stream ended');
    _active?.replace();
    final pull = _active = _Pull();
    final known = _fromEnds(pull, range, contentType, onData);
    if (known != null) return known;
    final HttpClientResponse res;
    try {
      res = await _connect(pull, range);
    } on _Refused catch (e) {
      pull.cancel();
      problem = e.message;
      return Response(e.status == 416 ? 416 : 502, body: e.message);
    } on _Cancelled {
      return Response(410, body: 'replaced by a newer request');
    }
    problem = null;
    final contentRange = res.headers.value(HttpHeaders.contentRangeHeader);
    final m = _contentRangeRe.firstMatch(contentRange ?? '');
    final from = m == null ? 0 : int.parse(m.group(1)!);
    final int? end = m != null
        ? int.parse(m.group(2)!) + 1
        : (res.contentLength >= 0 ? res.contentLength : null);
    final total = m != null ? int.tryParse(m.group(3)!) : end;
    if (total != null) ends.sized(total);
    return Response(res.statusCode,
        body: _body(pull, res, from, end, onData, total: total),
        headers: {
          'content-type': contentType,
          'accept-ranges': 'bytes',
          'cache-control': 'no-store',
          if (res.contentLength >= 0) 'content-length': '${res.contentLength}',
          if (contentRange != null) 'content-range': contentRange,
        });
  }

  static final _contentRangeRe = RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)');
  static final _rangeRe = RegExp(r'^bytes=(\d+)-(\d*)$');

  /// Answers from the remembered start or end of the file, as far as those
  /// go, without connecting to the provider yet.
  Response? _fromEnds(_Pull pull, String? range, String contentType, void Function()? onData) {
    final total = ends.total;
    final m = _rangeRe.firstMatch(range ?? 'bytes=0-');
    if (total == null || m == null) return null;
    final from = int.parse(m.group(1)!);
    final asked = m.group(2)!.isEmpty ? total : int.parse(m.group(2)!) + 1;
    final end = asked > total ? total : asked;
    if (from >= end) return null;
    final data = ends.at(from, end);
    if (data == null) return null;
    return Response(range == null ? 200 : 206,
        body: _body(pull, null, from, end, onData, total: total, known: data),
        headers: {
          'content-type': contentType,
          'accept-ranges': 'bytes',
          'cache-control': 'no-store',
          'content-length': '${end - from}',
          if (range != null) 'content-range': 'bytes $from-${end - 1}/$total',
        });
  }

  Future<HttpClientResponse> _connect(_Pull pull, String? range) async {
    for (var i = 0;; i++) {
      if (pull.cancelled) throw const _Cancelled();
      int? status;
      try {
        final res = await pull.get(url, range);
        if (res.statusCode == 200 || res.statusCode == 206) {
          if (i > 0) log('provider let $name through after $i ${i == 1 ? 'retry' : 'retries'}');
          return res;
        }
        status = res.statusCode;
      } catch (_) {
        if (pull.cancelled) throw const _Cancelled();
      }
      pull.disconnect();
      final again = status == null || _tryAgain.contains(status);
      if (!again || i >= retryDelays.length) {
        log('provider ${status == null ? 'could not be reached' : 'answered $status'} for $name');
        throw _Refused(
            status,
            switch (status) {
              null => 'Could not reach the provider.',
              403 || 429 || 458 || 509 =>
                'The provider is refusing this right now ($status). It allows one stream at a time, '
                    'so check nothing else is using the account.',
              404 => 'The provider doesn\'t have this file any more (404).',
              _ => 'The provider answered $status.',
            });
      }
      if (i == 0) log('provider ${status == null ? 'unreachable' : 'busy ($status)'} for $name (${range ?? 'start'}), retrying');
      await pull.wait(retryDelays[i]);
    }
  }

  Future<HttpClientResponse> _resume(_Pull pull, int pos, int end) async {
    final HttpClientResponse res;
    try {
      res = await _connect(pull, 'bytes=$pos-${end - 1}');
    } on _Refused catch (e) {
      problem = e.message;
      rethrow;
    }
    final m = _contentRangeRe.firstMatch(res.headers.value(HttpHeaders.contentRangeHeader) ?? '');
    if (res.statusCode != 206 || m == null || int.parse(m.group(1)!) != pos) {
      throw HttpException('$name can\'t be resumed');
    }
    return res;
  }

  Stream<List<int>> _body(
      _Pull pull, HttpClientResponse? first, int from, int? end, void Function()? onData,
      {int? total, Uint8List? known}) {
    Stream<List<int>> run() async* {
      var res = first;
      var pos = from;
      var emptyTries = 0;
      final tail = known == null && total != null ? ends.tailFrom(from) : null;
      try {
        if (known != null) {
          yield known;
          pos += known.length;
          if (pos >= end!) return;
          // A player that only wanted the index is about to ask for another
          // part; don't use up the connection for nothing.
          await pull.wait(const Duration(milliseconds: 400));
          res = await _resume(pull, pos, end);
        }
        while (true) {
          try {
            await for (final data in res!.timeout(stallTimeout)) {
              ends.addStart(pos, data);
              tail?.add(data);
              pos += data.length;
              emptyTries = 0;
              onData?.call();
              yield data;
            }
          } catch (_) {
            // Cut off or stalled: carry on below.
          }
          if (tail != null && pos == total) ends.setTail(from, tail.takeBytes());
          if (pull.cancelled || end == null || pos >= end) return;
          if (++emptyTries > 3) throw HttpException('$name kept being cut off');
          pull.disconnect();
          log('$name was cut off by the provider, carrying on');
          res = await _resume(pull, pos, end);
        }
      } on _Cancelled {
        return;
      } finally {
        pull.cancel();
      }
    }

    // Closes the connection as soon as the reader goes away; an async* alone
    // would only notice at the next piece of data.
    StreamSubscription<List<int>>? sub;
    late final StreamController<List<int>> out;
    out = StreamController<List<int>>(
      onListen: () => sub = run().listen(out.add, onError: out.addError, onDone: () {
        // Replaced by a newer request: the player has already let go of this one.
        if (!pull.replaced) out.close();
      }),
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () {
        pull.cancel();
        unawaited(sub?.cancel());
      },
    );
    return out.stream;
  }
}

/// The start and end of one file, remembered while it is being watched.
/// Players read those (the index) every time they open it or skip.
class FileEnds {
  static int maxStart = 16 << 20, maxTail = 16 << 20; // tests lower these

  final String url;
  int? total;
  final _start = BytesBuilder(copy: false);
  int _tailAt = 0;
  Uint8List? _tail;

  FileEnds(this.url);

  void sized(int size) {
    if (total != null && total != size) {
      _start.clear();
      _tail = null;
    }
    total = size;
  }

  void addStart(int at, List<int> data) {
    if (at == _start.length && at < maxStart) _start.add(data);
  }

  /// Collects a read starting at [from], if it is near the end.
  BytesBuilder? tailFrom(int from) {
    final t = total;
    return t != null && from > 0 && t - from <= maxTail ? BytesBuilder(copy: false) : null;
  }

  void setTail(int from, Uint8List data) {
    if (_tail != null && _tail!.length >= data.length) return;
    _tailAt = from;
    _tail = data;
  }

  /// What is remembered from [from] on, up to [end]; null if nothing.
  Uint8List? at(int from, int end) {
    if (from < _start.length) {
      final all = _start.toBytes();
      return Uint8List.sublistView(all, from, end < all.length ? end : all.length);
    }
    final tail = _tail;
    if (tail == null || from < _tailAt) return null;
    return Uint8List.sublistView(tail, from - _tailAt, end - _tailAt);
  }
}

/// One request's connection to the provider.
class _Pull {
  HttpClient? _client;
  bool cancelled = false;
  bool replaced = false;
  final _cancel = Completer<void>();

  Future<HttpClientResponse> get(String url, String? range) async {
    final c = _client = HttpClient()
      ..userAgent = userAgent
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 10);
    final req = await c.getUrl(Uri.parse(url));
    req.followRedirects = true;
    req.maxRedirects = 5;
    if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
    return req.close().timeout(const Duration(seconds: 15));
  }

  Future<void> wait(Duration d) => Future.any([Future<void>.delayed(d), _cancel.future]);

  void disconnect() {
    _client?.close(force: true);
    _client = null;
  }

  void replace() {
    replaced = true;
    cancel();
  }

  void cancel() {
    if (!cancelled) {
      cancelled = true;
      _cancel.complete();
    }
    disconnect();
  }
}

class _Refused implements Exception {
  final int? status;
  final String message;
  const _Refused(this.status, this.message);
}

class _Cancelled implements Exception {
  const _Cancelled();
}
