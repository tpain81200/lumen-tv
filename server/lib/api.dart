import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lumen_core/now/answers.dart';
import 'package:lumen_core/models.dart';
import 'package:lumen_core/sources/net.dart';
import 'package:lumen_core/vod.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_static/shelf_static.dart';

import 'auth.dart';
import 'catalog.dart';
import 'prefs.dart';
import 'services.dart';
import 'streams.dart';
import 'vod.dart';

part 'pictures_api.dart';
part 'vod_api.dart';

final _idRe = RegExp(r'^[A-Za-z0-9_.:\-]{1,200}$');
final _hexRe = RegExp(r'^[0-9a-f]{32}$');
final _hlsFileRe = RegExp(r'^(index\.m3u8|seg_\d{6}\.ts)$');

Response _json(Object body, {int status = 200, Map<String, String>? headers}) => Response(
      status,
      body: jsonEncode(body),
      headers: {'content-type': 'application/json', 'cache-control': 'no-store', ...?headers},
    );

Map<String, dynamic> _prog(Programme p) => {
      't': p.title,
      'd': p.description,
      's': p.start.millisecondsSinceEpoch,
      'e': p.end.millisecondsSinceEpoch,
    };

Future<Map<String, dynamic>> _body(Request r, {int maxBytes = 4096}) async {
  final text = await r.readAsString().timeout(const Duration(seconds: 10));
  if (text.length > maxBytes) throw const FormatException('too large');
  final j = text.isEmpty ? <String, dynamic>{} : jsonDecode(text);
  if (j is! Map<String, dynamic>) throw const FormatException('expected an object');
  return j;
}

/// Content-Security-Policy etc. for every response.
Middleware securityHeaders() => (inner) => (r) async {
      final res = await inner(r);
      return res.change(headers: {
        'x-content-type-options': 'nosniff',
        'referrer-policy': 'no-referrer',
        'x-frame-options': 'DENY',
      });
    };

class Api {
  final Auth auth;
  final Services services;
  final StreamManager streams;
  final VpnCheck vpn;

  Catalog get catalog => services.catalog;
  PrefsStore get prefs => services.prefs;
  final bool requireMullvad;
  final String webDir;
  final String ffmpeg;

  Api({
    required this.auth,
    required this.services,
    required this.streams,
    required this.vpn,
    required this.requireMullvad,
    required this.webDir,
    this.ffmpeg = 'ffmpeg',
  });

  Handler get handler {
    final static = Directory(webDir).existsSync()
        ? createStaticHandler(webDir, defaultDocument: 'index.html')
        : (Request r) => Response.notFound('web app not built');
    return const Pipeline()
        .addMiddleware(securityHeaders())
        .addHandler((Request r) async {
      final path = r.url.path;
      try {
        if (path == 'healthz') return Response.ok('ok');
        if (path.startsWith('api/')) return await _api(r, path.substring(4));
        if (path.startsWith('hls/')) return await _hls(r, path.substring(4));
        if (path.startsWith('media/')) return await _media(r, path.substring(6));
        var res = await static(r);
        // Page addresses (/channels, /search, /watch…) are handled by the app
        // itself: answer them with the app so reloads and bookmarks work.
        if (res.statusCode == 404 && r.method == 'GET' && !path.split('/').last.contains('.')) {
          final index = File('$webDir/index.html');
          if (await index.exists()) {
            res = Response.ok(index.openRead(),
                headers: {'content-type': 'text/html; charset=utf-8'});
          }
        }
        return _staticHeaders(path, res);
      } on FormatException catch (e) {
        return _json({'error': 'bad request: ${e.message}'}, status: 400);
      } on TimeoutException {
        return _json({'error': 'timeout'}, status: 408);
      }
    });
  }

  /// Renderer files (canvaskit/skwasm, icons, fonts) rarely change: cache a
  /// week. Everything else revalidates, so a new deploy shows up on reload
  /// (the server answers 304 when nothing changed). Cross-origin isolation lets
  /// the WebAssembly renderer draw on a background thread.
  Response _staticHeaders(String path, Response res) {
    final longLived = path.startsWith('canvaskit/') ||
        path.startsWith('icons/') ||
        path.startsWith('assets/fonts/') ||
        path.startsWith('assets/packages/') ||
        path == 'hls.min.js';
    return res.change(headers: {
      'cache-control': longLived ? 'public, max-age=604800' : 'no-cache',
      'cross-origin-opener-policy': 'same-origin',
      'cross-origin-embedder-policy': 'credentialless',
    });
  }

  bool _secure(Request r) =>
      r.headers['x-forwarded-proto'] == 'https' || r.requestedUri.scheme == 'https';

  Future<Response> _api(Request r, String path) async {
    // Public endpoints.
    if (path == 'login' && r.method == 'POST') {
      final b = await _body(r);
      final ip = clientIp(r);
      final why = auth.attempt(ip, '${b['user'] ?? ''}', '${b['password'] ?? ''}');
      if (why != null) {
        log('login refused ($why) from $ip');
        return _json(
          {'error': why == 'wrong' ? 'Wrong username or password.' : 'Too many attempts. Try again later.'},
          status: why == 'wrong' ? 401 : 429,
        );
      }
      log('login ok from $ip');
      return _json({'user': auth.user},
          headers: {'set-cookie': Auth.cookieHeader(auth.issue(), secure: _secure(r))});
    }
    if (path == 'logout' && r.method == 'POST') {
      return _json({'ok': true}, headers: {
        'set-cookie': Auth.cookieHeader('', secure: _secure(r), maxAge: Duration.zero),
      });
    }

    if (!auth.isAuthed(r)) return _json({'error': 'login required'}, status: 401);

    switch ((r.method, path)) {
      case ('GET', 'me'):
        return _json({'user': auth.user});
      case ('GET', 'prefs'):
        return _json(prefs.toJson());
      case ('POST', 'prefs'):
        // {kind: favorites|pinnedGroups|guideGroups|shows|reminders, ids: [...], on: true|false}
        // or {kind: ..., order: [...]} to move items,
        // or {kind: ..., all: [...]} for the whole list.
        final b = await _body(r, maxBytes: 512 * 1024);
        final all = b['all'];
        if (all is List) {
          final err = await prefs.replace('${b['kind']}', [for (final i in all) '$i']);
          if (err != null) return _json({'error': err}, status: 400);
          return _json(prefs.toJson());
        }
        final order = b['order'];
        if (order is List) {
          final err = await prefs.reorder('${b['kind']}', [for (final i in order) '$i']);
          if (err != null) return _json({'error': err}, status: 400);
          return _json(prefs.toJson());
        }
        final ids = b['ids'];
        if (ids is! List) return _json({'error': 'bad request'}, status: 400);
        final err = await prefs.apply('${b['kind']}', [for (final i in ids) '$i'], b['on'] == true);
        if (err != null) return _json({'error': err}, status: 400);
        return _json(prefs.toJson());
      case ('GET', 'status'):
        return _json(_status());
      case ('POST', 'source'):
        // {id}: switch every device to another IPTV service.
        final b = await _body(r);
        if (!await services.switchTo('${b['id'] ?? ''}')) {
          return _json({'error': 'unknown service'}, status: 400);
        }
        return _json(_status());
      case ('POST', 'sources/add'):
        // {name, playlistUrl, epgUrl} or {name, xtreamServer, xtreamUser, xtreamPass}
        final b = await _body(r, maxBytes: 16 * 1024);
        String? f(String k) => b[k] is String ? b[k] as String : null;
        final (id, err) = await services.add(
          name: f('name') ?? '',
          playlistUrl: f('playlistUrl'),
          epgUrl: f('epgUrl'),
          xtreamServer: f('xtreamServer'),
          xtreamUser: f('xtreamUser'),
          xtreamPass: f('xtreamPass'),
        );
        if (err != null) return _json({'error': err}, status: 400);
        return _json({'id': id, ..._status()});
      case ('POST', 'sources/remove'):
        final b = await _body(r);
        final err = await services.remove('${b['id'] ?? ''}');
        if (err != null) return _json({'error': err}, status: 400);
        return _json(_status());
      case ('GET', 'library'):
        return _library();
      case ('POST', 'reload'):
        unawaited(catalog.refresh());
        return _json({'ok': true});
      case ('GET', 'guide'):
        return _guide(r);
      case ('GET', 'now'):
        return _now();
      case ('GET', 'scores'):
        return _json(await answerScores(catalog.games));
      case ('POST', 'pictures'):
        return _pictures(r);
      case ('GET', 'search'):
        return _search(r);
      case ('POST', 'watch'):
        return _watch(r);
      case ('POST', 'leave'):
        final b = await _body(r);
        final cid = '${b['clientId'] ?? ''}';
        if (_hexRe.hasMatch(cid)) await streams.leave(cid);
        return _json({'ok': true});
    }
    if (r.method == 'GET' && path.startsWith('logo/')) return _logo(path.substring(5));
    if (path.startsWith('vod/')) return _vod(r, path.substring(4));
    return _json({'error': 'not found'}, status: 404);
  }

  Map<String, dynamic> _status() => {
        'vpn': vpn.toJson(),
        'requireMullvad': requireMullvad,
        'loading': catalog.loading,
        'error': catalog.error,
        'guideLoading': catalog.guideLoading,
        'guideError': catalog.guideError,
        'stream': streams.status(),
        'source': services.activeId,
        'vod': services.vod != null,
        'sources': services.list,
      };

  Response _library() {
    final lib = catalog.library;
    return _json({
      ..._status(),
      'categories': [
        for (final c in lib?.categories ?? const <Category>[]) {'i': c.id, 'n': c.name},
      ],
      'channels': [
        for (final c in lib?.channels ?? const <Channel>[])
          {
            'i': c.id,
            'n': c.number,
            't': c.name,
            'c': c.categoryId,
            if (c.logo != null) 'l': 1,
            if (c.epgId != null) 'e': 1,
          },
      ],
    });
  }

  Future<Response> _guide(Request r) async {
    final ids = (r.url.queryParameters['ids'] ?? '')
        .split(',')
        .where((s) => s.isNotEmpty)
        .take(300)
        .toList();
    final now = DateTime.now();
    final from = now.subtract(const Duration(hours: 1));
    final out = <String, dynamic>{};
    // Fetch per-channel listings a few at a time.
    final queue = [for (final id in ids) if (catalog.byId[id] != null) catalog.byId[id]!];
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final c = queue.removeLast();
        final progs = await catalog.programmes(c);
        out[c.id] = [for (final p in progs) if (p.end.isAfter(from)) _prog(p)];
      }
    }

    await Future.wait(List.generate(6, (_) => worker()));
    return _json(out);
  }

  Response _search(Request r) {
    final q = (r.url.queryParameters['q'] ?? '').trim();
    if (q.isEmpty || q.length > 100) return _json({'channels': [], 'programmes': []});
    return _json({
      'channels': [for (final h in catalog.searchChannelsFor(q)) h.channel.id],
      'programmes': [
        for (final h in catalog.searchProgrammesFor(q)) {'i': h.channel.id, ..._prog(h.programme)},
      ],
    });
  }

  Future<Response> _watch(Request r) async {
    final b = await _body(r);
    final cid = '${b['clientId'] ?? ''}';
    final chId = '${b['channelId'] ?? ''}';
    if (!_hexRe.hasMatch(cid) || !_idRe.hasMatch(chId)) {
      return _json({'error': 'bad request'}, status: 400);
    }
    final ch = catalog.byId[chId];
    if (ch == null) return _json({'error': 'unknown channel'}, status: 404);
    if (requireMullvad && !vpn.ok) {
      unawaited(vpn.run());
      return _json({'error': 'Mullvad is not connected, so streams are blocked.', 'vpn': vpn.toJson()},
          status: 503);
    }
    final res = await streams.watch(ch, cid);
    return switch (res) {
      WatchOk(:final sessionId) => _json({'url': '/hls/$sessionId/$cid/index.m3u8', 'channelId': ch.id}),
      WatchBusy(:final channel, :final viewers) => _json(
          {'busy': true, 'channelId': channel.id, 'title': channel.name, 'viewers': viewers},
          status: 409),
      WatchFailed(:final message) => _json({'error': message}, status: 502),
    };
  }

  Future<Response> _logo(String id) async {
    if (!_idRe.hasMatch(id)) return Response.notFound('');
    final ch = catalog.byId[id];
    // No logo (unknown channel, or the provider has none) is normal: answer
    // "no content" rather than 404, which intrusion-detection tools count as probing.
    if (ch == null) return Response(204, headers: {'cache-control': 'private, max-age=3600'});
    final l = await catalog.logo(ch);
    if (l == null) return Response(204, headers: {'cache-control': 'private, max-age=3600'});
    return Response.ok(l.$1, headers: {'content-type': l.$2, 'cache-control': 'private, max-age=86400'});
  }

  Future<Response> _hls(Request r, String path) async {
    if (!auth.isAuthed(r)) return Response(401);
    final parts = path.split('/');
    if (parts.length != 3 ||
        !_hexRe.hasMatch(parts[0]) ||
        !_hexRe.hasMatch(parts[1]) ||
        !_hlsFileRe.hasMatch(parts[2])) {
      return Response.notFound('');
    }
    final dir = streams.sessionDir(parts[0]);
    // The stream existed but has ended (channel changed, server restarted):
    // 410 Gone tells the player to ask for the channel again, and isn't a
    // probing signal the way repeated 404s are.
    if (dir == null) return Response(410, body: 'stream ended');
    final isPlaylist = parts[2] == 'index.m3u8';
    if (isPlaylist) {
      streams.touch(parts[0], parts[1]);
    } else {
      streams.segmentServed(parts[0], int.parse(parts[2].substring(4, 10)));
    }
    final f = File('${dir.path}/${parts[2]}');
    if (!await f.exists()) return Response(410, body: 'segment expired');
    return Response.ok(
      isPlaylist ? streams.playlistFor(parts[0], await f.readAsString(),
              from: int.tryParse(r.url.queryParameters['from'] ?? '') ?? 0,
              hold: int.tryParse(r.url.queryParameters['hold'] ?? '') ?? 0) : f.openRead(),
      headers: {
        'content-type': isPlaylist ? 'application/vnd.apple.mpegurl' : 'video/mp2t',
        'cache-control': isPlaylist ? 'no-store' : 'private, max-age=60',
      },
    );
  }
}
