import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import '../playback.dart';
import '../server_api.dart';
import '../sources/net.dart';
import '../web_fullscreen_web.dart';
import 'vod_data.dart';
import 'vod_recovery.dart';

@JS('Hls')
extension type _Hls._(JSObject _) implements JSObject {
  external _Hls([JSAny? config]);
  external static bool isSupported();
  external void loadSource(String url);
  external void attachMedia(web.HTMLVideoElement video);
  external void recoverMediaError();
  external void stopLoad();
  external void destroy();
  external void on(String event, JSFunction callback);
}

extension type _HlsError._(JSObject _) implements JSObject {
  external bool get fatal;
  external String get type;
}

/// Browser movie player. The server converts the file into a stream the
/// browser can play, starting at a chosen time; seeking within what's already
/// converted is instant, further away it restarts the conversion there.
class VodPlayer extends ChangeNotifier {
  final Playback live;
  final VodRepo repo;
  final web.HTMLVideoElement _el = web.HTMLVideoElement();
  _Hls? _hls;
  late final void Function() _withdraw;
  Timer? _ping;
  Timer? _save;
  Timer? _tick;
  int _token = 0;
  final _recovery = VodRecovery();
  Timer? _again; // starting again soon
  int _offset = 0; // seconds into the film where the current stream starts

  VodPlayRequest? request;
  bool loading = false;
  bool buffering = false;
  bool playing = false;
  bool ended = false;
  String? error;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;

  List<(String, String)> audioTracks = const [];
  List<(String, String)> subtitleTracks = const [];
  String? audioId;
  String? subtitleId;
  bool get canPickTracks => false;

  VodPlayer(this.live, this.repo) {
    live.lend();
    _el
      ..autoplay = true
      ..playsInline = true
      ..controls = false;
    _el.style
      ..setProperty('width', '100%')
      ..setProperty('height', '100%')
      ..setProperty('object-fit', 'contain')
      ..setProperty('background', 'black')
      ..setProperty('pointer-events', 'none');
    void on(String name, void Function() f) =>
        _el.addEventListener(name, ((web.Event _) => f()).toJS);
    on('waiting', () => _set(() => buffering = true));
    on(
        'playing',
        () => _set(() {
              buffering = false;
              playing = true;
            }));
    on(
        'pause',
        () => _set(() {
              playing = false;
              _saveNow();
            }));
    on('ended', () {
      ended = true;
      _saveNow(finished: true);
      notifyListeners();
    });
    _withdraw = offerFullscreenVideo(_el, (wasPaused) {
      if (!wasPaused && !ended && request != null) _el.play().toDart.then((_) {}, onError: (_) {});
    });
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (loading) return;
      final p = Duration(milliseconds: ((_offset + _el.currentTime) * 1000).round());
      if (p.inSeconds != position.inSeconds) {
        position = p;
        _recovery.playedTo(p);
        notifyListeners();
      }
      final d = _el.duration;
      if (duration == Duration.zero && d.isFinite && d > 0) {
        duration = Duration(seconds: _offset + d.round());
        notifyListeners();
      }
    });
  }

  void _set(VoidCallback f) {
    f();
    notifyListeners();
  }

  Widget view({BoxFit fit = BoxFit.contain}) => HtmlElementView.fromTagName(
        tagName: 'div',
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        onElementCreated: (Object e) {
          final host = e as web.HTMLElement;
          host.style
            ..setProperty('width', '100%')
            ..setProperty('height', '100%')
            ..setProperty('pointer-events', 'none');
          host.append(_el);
        },
      );

  Future<void> open(VodPlayRequest r) async {
    _saveNow();
    _recovery.reset();
    request = r;
    ended = false;
    final known = r.episode?.length ?? (r.details?.dur ?? r.details?.duration ?? 0);
    duration = Duration(seconds: known);
    await _start(r.startAt);
  }

  Future<void> _start(int at) async {
    final r = request;
    if (r == null) return;
    final token = ++_token;
    _again?.cancel();
    loading = true;
    error = null;
    position = Duration(seconds: at);
    // What was on is over: don't let the rest of it play on behind.
    _hls?.stopLoad();
    _el.pause();
    notifyListeners();
    try {
      final s = await repo.play(r, clientId: live.clientId, hls: true, start: at);
      if (token != _token) return;
      _offset = s.offset;
      _load(s.url, token);
      _ping?.cancel();
      _ping = Timer.periodic(const Duration(seconds: 10), (_) => repo.ping(live.clientId));
      _save?.cancel();
      _save = Timer.periodic(const Duration(seconds: 15), (_) {
        if (playing) _saveNow();
      });
    } on VodBusy catch (e) {
      if (token == _token) error = '$e';
    } on NeedsLogin {
      if (token == _token) error = 'You have been signed out. Reload the page and sign in again.';
    } catch (e) {
      if (token == _token) error = describeError(e);
    } finally {
      if (token == _token) {
        loading = false;
        notifyListeners();
      }
    }
  }

  /// Starts again where it broke off; shows a message if that keeps failing.
  void _recover() {
    if (loading) return;
    final wait = _recovery.next(position);
    if (wait == null) {
      _set(() => error = 'Playback stopped. Press OK to try again.');
      return;
    }
    _saveNow();
    final token = ++_token;
    _set(() => loading = true);
    _again = Timer(wait, () {
      if (token == _token) unawaited(_start(position.inSeconds));
    });
  }

  void _load(String url, int token) {
    _hls?.destroy();
    _hls = null;
    if (_Hls.isSupported()) {
      final hls = _Hls({'startPosition': 0, 'maxBufferLength': 60}.jsify());
      var mediaErrors = 0;
      hls.on(
          'hlsError',
          ((JSString _, _HlsError data) {
            if (token != _token || !data.fatal) return;
            if (data.type == 'mediaError' && mediaErrors++ < 2) {
              hls.recoverMediaError();
            } else {
              _recover();
            }
          }).toJS);
      hls.loadSource(url);
      hls.attachMedia(_el);
      _hls = hls;
    } else {
      _el.src = url;
    }
    _el.play().toDart.then((_) {}, onError: (_) {});
  }

  void togglePause() {
    if (error != null) {
      unawaited(_start(position.inSeconds));
      return;
    }
    if (ended) {
      unawaited(seekTo(Duration.zero));
      return;
    }
    if (_el.paused) {
      _el.play().toDart.then((_) {}, onError: (_) {});
    } else {
      _el.pause();
    }
  }

  void pause() => _el.pause();

  Future<void> seekTo(Duration t) async {
    var s = t.inMilliseconds / 1000;
    if (s < 0) s = 0;
    if (duration > Duration.zero && s > duration.inSeconds - 2) s = duration.inSeconds - 2.0;
    ended = false;
    final local = s - _offset;
    final converted = _el.seekable.length > 0 ? _el.seekable.end(_el.seekable.length - 1) : 0.0;
    // The server keeps about half a minute behind the playhead.
    if (local >= 0 && local <= converted && local >= _el.currentTime - 30) {
      _el.currentTime = local;
      position = Duration(milliseconds: (s * 1000).round());
      notifyListeners();
      return;
    }
    await _start(s.floor());
  }

  void setAudio(String id) {}
  void setSubtitle(String? id) {}

  void _saveNow({bool finished = false}) {
    final r = request;
    if (r == null || loading) return;
    final d = duration.inSeconds;
    final p = finished ? d : position.inSeconds;
    if (p < 5 && !finished) return;
    unawaited(repo.saveProgress(r, p, d));
  }

  Future<void> close() async {
    _saveNow();
    _token++;
    _again?.cancel();
    _ping?.cancel();
    _save?.cancel();
    _tick?.cancel();
    _hls?.destroy();
    _hls = null;
    _withdraw();
    _el.removeAttribute('src');
    _el.load();
    _el.remove();
    request = null;
    final resumeLive = live.hasPending;
    live.giveBack();
    if (!resumeLive) {
      web.window.navigator.sendBeacon(
          ServerApi.url('/api/leave').toString(), '{"clientId":"${live.clientId}"}'.toJS);
    }
  }
}
