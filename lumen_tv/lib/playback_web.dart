import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';

import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;

import 'live_window.dart';
import 'web_fullscreen_web.dart';
import 'models.dart';

// hls.js is loaded by web/index.html.
@JS('Hls')
extension type _Hls._(JSObject _) implements JSObject {
  external _Hls([JSAny? config]);
  external static bool isSupported();
  external void loadSource(String url);
  external void attachMedia(web.HTMLVideoElement video);
  external void startLoad();
  external void recoverMediaError();
  external void destroy();
  external void on(String event, JSFunction callback);

  /// Where playback at the live edge would be, in the video's time.
  external double? get liveSyncPosition;
}

extension type _HlsLevel._(JSObject _) implements JSObject {
  external _HlsDetails get details;
}

extension type _HlsDetails._(JSObject _) implements JSObject {
  /// The end of the newest segment, in the video's time, and the length of
  /// everything in the playlist.
  external double get edge;
  external double get totalduration;
}

extension type _HlsError._(JSObject _) implements JSObject {
  external bool get fatal;
  external String get type;
  external String? get details;
}

/// The browser keeps its id in localStorage; nothing to prepare.
Future<void> preparePlayback(SharedPreferences prefs) async {}

/// Browser player. Asks the server to start the channel (it converts the
/// provider's stream to HLS through the VPN), then plays it with hls.js, or
/// natively on Safari. One <video> element is moved between the guide preview
/// and the full-screen page, so switching between them never restarts playback.
class Playback extends ChangeNotifier {
  final web.HTMLVideoElement _video = web.HTMLVideoElement();
  final List<_Host> _hosts = [];
  _Hls? _hls;
  int _token = 0;
  String? _startingId; // channel whose start request is in flight

  /// The channel being started (asked of the server, not playing yet).
  String? get startingId => _startingId;
  int _retries = 0;

  Channel? current;
  List<Channel> list = const [];
  bool buffering = false;
  String? error;
  bool subtitlesOn = false; // the server drops subtitles; kept for a shared API

  /// Set when another viewer is on a different channel (the account allows one stream).
  String? busyChannelId;

  /// True when the browser blocked autoplay; the next click/OK starts it.
  bool needsTap = false;

  // ------------------------------------------------- pause, rewind, go live

  /// Paused by the viewer.
  bool paused = false;
  bool _diedPaused = false;
  double? _oldest; // where the server's kept part starts, in the video's time
  String? _url;
  Timer? _keepTimer;

  /// Where live is, in the video's time.
  double? get _live {
    final r = _video.seekable;
    final h = _hls;
    final end = h != null ? _edge : (r.length == 0 ? null : r.end(r.length - 1));
    final sync = h != null ? h.liveSyncPosition : (end == null ? null : end - 12);
    final lead = _lead;
    if (sync == null || end == null || lead == null) return sync;
    return max(sync, min(lead + _now, end - 4));
  }

  /// hls.js's own idea of live can be well behind where a channel really
  /// started playing, so a short rewind would still look live. This keeps the
  /// furthest ahead it has played, as the video's time less the clock's.
  double? _lead;
  double? _edge; // where the newest segment ends
  static double get _now => DateTime.now().millisecondsSinceEpoch / 1000;

  void _noteLead() {
    if (_video.paused || _video.readyState < 3) return;
    final d = _video.currentTime - _now;
    _lead = max(_lead ?? d, d);
  }

  double? get _start {
    if (_hls != null) return _oldest;
    final r = _video.seekable;
    return r.length == 0 ? null : r.start(0);
  }

  static Duration _secs(double s) =>
      !s.isFinite || s <= 0 ? Duration.zero : Duration(milliseconds: (s * 1000).round());

  /// How far back it is possible to go.
  Duration get rewindable {
    final l = _live, s = _start;
    return current == null || l == null || s == null ? Duration.zero : _secs(l - s);
  }

  Duration get behind {
    final l = _live;
    return current == null || l == null ? Duration.zero : _secs(l - _video.currentTime);
  }

  bool get atLive => !paused && behind < LiveWindow.liveSlack;

  /// The page's player keeps this up to date by itself.
  Future<void> refreshWindow() async {}

  void togglePause() {
    if (current == null || _startingId != null) return;
    if (needsTap) return resume();
    if (!paused) {
      _noteLead();
      paused = true;
      _video.pause();
      // Safari stops asking for more while paused, and the server would
      // think this device had left.
      _keepTimer ??= Timer.periodic(const Duration(seconds: 8), (_) {
        final u = _url;
        if (!paused || u == null) {
          _keepTimer?.cancel();
          _keepTimer = null;
        } else {
          unawaited(http.get(Uri.parse(u)).then((_) {}, onError: (_) {}));
        }
      });
      notifyListeners();
      return;
    }
    if (_diedPaused) {
      unawaited(_watch(current!, ++_token, retry: true));
      return;
    }
    final oldest = _start;
    if (oldest != null && _video.currentTime < oldest) {
      // Paused for longer than the server keeps: the oldest there is.
      unawaited(seekBehind(rewindable - const Duration(seconds: 20)));
      return;
    }
    paused = false;
    resume();
    notifyListeners();
  }

  /// Plays from [to] behind live.
  Future<void> seekBehind(Duration to) async {
    _noteLead();
    final l = _live, s = _start;
    if (current == null || l == null || s == null) return;
    final at = l - (to < LiveWindow.liveSlack ? 0 : to.inMilliseconds / 1000);
    _video.currentTime = max(at, min(l, s + 2));
    paused = false;
    resume();
    notifyListeners();
  }

  void goLive() => unawaited(seekBehind(Duration.zero));

  /// Direct provider sign-in isn't offered on the website; always false.
  bool direct = false;

  /// A short message (e.g. "someone else is watching X") shown for a few
  /// seconds while the current channel keeps playing.
  String? notice;
  Timer? _noticeTimer;

  /// Looks up a channel name for messages (set by AppState).
  String Function(String id)? channelName;

  final String clientId = _clientId();

  Playback() {
    _video
      ..autoplay = true
      ..playsInline = true
      ..controls = false;
    _video.style
      ..setProperty('width', '100%')
      ..setProperty('height', '100%')
      ..setProperty('object-fit', 'contain')
      ..setProperty('background', 'black')
      ..setProperty('pointer-events', 'none');
    void on(String name, void Function() f) =>
        _video.addEventListener(name, ((web.Event _) => f()).toJS);
    on('waiting', () => _set(() => buffering = true));
    on(
        'playing',
        () => _set(() {
              buffering = false;
              needsTap = false;
              paused = false;
              error = null;
              _retries = 0;
            }));
    offerFullscreenVideo(_video, (_) {
      if (current != null && !paused) resume();
    });
    web.window.addEventListener('pagehide', ((web.Event _) => _leaveBeacon()).toJS);
  }

  static String _clientId() {
    const key = 'lumen_client_id';
    final saved = web.window.localStorage.getItem(key);
    if (saved != null && RegExp(r'^[0-9a-f]{32}$').hasMatch(saved)) return saved;
    final r = Random.secure();
    final id = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    web.window.localStorage.setItem(key, id);
    return id;
  }

  void _set(VoidCallback f) {
    f();
    notifyListeners();
  }

  int get index {
    final c = current;
    return c == null ? -1 : list.indexWhere((x) => x.id == c.id);
  }

  void setSubtitles(bool on) {}

  void play(Channel ch, List<Channel> within) {
    if (lent) {
      _afterLend = (ch, within);
      return;
    }
    list = within;
    if (current?.id == ch.id && error == null) {
      if (needsTap) resume();
      if (paused) togglePause();
      notifyListeners();
      return;
    }
    if (_startingId == ch.id) return; // double-click: already starting
    // Keep the current channel playing until the new one has actually started.
    _startingId = ch.id;
    busyChannelId = null;
    buffering = true;
    _retries = 0;
    _showNotice(null);
    _watch(ch, ++_token);
  }

  /// Stops playing and tells the server this browser has left.
  void stop() {
    _token++;
    _startingId = null;
    current = null;
    paused = false;
    buffering = false;
    error = null;
    _stopMedia();
    _leaveBeacon();
    notifyListeners();
  }

  /// Movies use their own video element (see VodPlayer); nothing to lend.
  bool lent = false;
  void lend() {
    stop();
    lent = true;
  }

  void giveBack() {
    lent = false;
    final next = _afterLend;
    _afterLend = null;
    if (next != null) play(next.$1, next.$2);
  }

  (Channel, List<Channel>)? _afterLend;
  bool get hasPending => _afterLend != null;

  // The browser frees the stream on page hide (see the constructor).
  void suspend() {}
  void wake() {}

  void _showNotice(String? text) {
    _noticeTimer?.cancel();
    notice = text;
    if (text != null) {
      _noticeTimer = Timer(const Duration(seconds: 8), () => _set(() => notice = null));
    }
    notifyListeners();
  }

  /// Starts playback after the browser blocked autoplay (needs a click/OK).
  void resume() {
    _video.play().toDart.then((_) => _set(() => needsTap = false), onError: (_) {});
  }

  Future<void> _watch(Channel ch, int token, {bool retry = false}) async {
    try {
      final res = await http.post(
        Uri.base.resolve('/api/watch'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'channelId': ch.id, 'clientId': clientId}),
      );
      if (token != _token) return;
      _startingId = null;
      final body =
          res.body.isEmpty ? <String, dynamic>{} : jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200) {
        current = ch;
        error = null;
        _load(Uri.base.resolve(body['url'] as String).toString(), token);
        notifyListeners();
        return;
      }
      String message;
      if (res.statusCode == 409) {
        busyChannelId = '${body['channelId']}';
        final name = channelName?.call(busyChannelId!) ?? 'another channel';
        message = 'Someone else is watching $name, and your plan allows one stream. '
            'Choose $name to join them.';
      } else if (res.statusCode == 401) {
        message = 'You have been signed out. Reload the page and sign in again.';
      } else {
        message = '${body['error'] ?? 'The channel could not be started.'}';
      }
      _refused(message, retry);
    } catch (e) {
      if (token != _token) return;
      _startingId = null;
      _refused('Could not reach the Lumen TV server.', retry);
    }
  }

  /// The new channel didn't start. If something is still playing, keep it and
  /// say why briefly; if the stream we were on died, show it as an error.
  void _refused(String message, bool retry) {
    buffering = false;
    if (retry || current == null) {
      if (retry) {
        _stopMedia();
        error = message;
      }
      if (current == null) _showNotice(message);
    } else {
      _showNotice(message);
    }
    notifyListeners();
  }

  void _load(String url, int token) {
    _stopMedia();
    paused = false;
    _diedPaused = false;
    _url = url;
    if (_Hls.isSupported()) {
      final hls = _Hls({
        'liveSyncDurationCount': 3,
        'manifestLoadingMaxRetry': 6,
        'levelLoadingMaxRetry': 6,
        'fragLoadingMaxRetry': 6,
        'backBufferLength': 60, // rewinding further back fetches it again
      }.jsify());
      hls.on(
          'hlsError',
          ((JSString _, _HlsError data) {
            if (token != _token || !data.fatal) return;
            if (data.type == 'mediaError') {
              hls.recoverMediaError();
            } else if (paused) {
              _diedPaused = true; // start again when the viewer comes back
            } else if (_retries++ < 3 && current != null) {
              // The server may have restarted or ended the stream: ask again.
              _watch(current!, token, retry: true);
            } else {
              _set(() {
                buffering = false;
                error = 'The stream stopped (${data.details ?? data.type}).';
              });
            }
          }).toJS);
      hls.on(
          'hlsLevelUpdated',
          ((JSString _, _HlsLevel data) {
            if (token != _token) return;
            _edge = data.details.edge;
            _oldest = data.details.edge - data.details.totalduration;
            _noteLead();
          }).toJS);
      hls.loadSource(url);
      hls.attachMedia(_video);
      _hls = hls;
    } else if (_video.canPlayType('application/vnd.apple.mpegurl').isNotEmpty) {
      _video.src = url; // Safari plays HLS itself
    } else {
      _set(() => error = 'This browser cannot play live streams.');
      return;
    }
    _video.play().toDart.then((_) {}, onError: (_) {
      if (token == _token) _set(() => needsTap = true);
    });
  }

  void _stopMedia() {
    _hls?.destroy();
    _hls = null;
    _oldest = _edge = _lead = null;
    _url = null;
    _video.removeAttribute('src');
    _video.load();
  }

  void _leaveBeacon() {
    web.window.navigator.sendBeacon('/api/leave', jsonEncode({'clientId': clientId}).toJS);
  }

  // ------------------------------------------------------------ video surface

  Widget view({BoxFit fit = BoxFit.contain}) => _VideoHost(this);

  void _attach(web.HTMLElement el, bool Function() isCurrent) {
    _hosts.add(_Host(el, isCurrent));
    _refreshHost();
  }

  void _detach(web.HTMLElement el) {
    _hosts.removeWhere((h) => h.el == el);
    _refreshHost();
  }

  /// Shows the video in the surface on the screen that's on top (the full-screen
  /// page over the guide), even if the guide rebuilds its preview meanwhile.
  void _refreshHost() {
    if (_hosts.isEmpty) return;
    final target = _hosts.lastWhere((h) => h.isCurrent(), orElse: () => _hosts.last).el;
    if (_video.parentElement != target) _moveTo(target);
  }

  /// Browsers pause a <video> that is moved in the page; carry on playing.
  void _moveTo(web.HTMLElement host) {
    final wasPlaying = current != null && error == null && !needsTap && !paused;
    host.append(_video);
    if (wasPlaying) _playWhenOnPage(host, 0);
  }

  /// Flutter creates a view's element before putting it on the page, and a
  /// <video> outside the page can't play; wait until it's attached.
  void _playWhenOnPage(web.HTMLElement host, int tries) {
    if (_video.parentElement != host) return;
    if (host.isConnected) {
      _video.play().toDart.then((_) {}, onError: (_) => _set(() => needsTap = true));
    } else if (tries < 100) {
      Future<void>.delayed(
          const Duration(milliseconds: 30), () => _playWhenOnPage(host, tries + 1));
    }
  }
}

class _Host {
  final web.HTMLElement el;
  final bool Function() isCurrent;
  _Host(this.el, this.isCurrent);
}

class _VideoHost extends StatefulWidget {
  final Playback playback;
  const _VideoHost(this.playback);

  @override
  State<_VideoHost> createState() => _VideoHostState();
}

class _VideoHostState extends State<_VideoHost> {
  web.HTMLElement? _el;

  /// On screen = tickers enabled (the shell turns them off for hidden pages,
  /// and a full-screen route turns them off for the pages under it).
  bool _isCurrent() => mounted && TickerMode.of(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Runs when this surface becomes (or stops being) visible.
    TickerMode.of(context);
    widget.playback._refreshHost();
  }

  @override
  void dispose() {
    final el = _el;
    if (el != null) widget.playback._detach(el);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView.fromTagName(
      tagName: 'div',
      // Let clicks reach the Flutter widgets around the video (tap = full screen).
      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      onElementCreated: (Object e) {
        final el = e as web.HTMLElement;
        el.style
          ..setProperty('width', '100%')
          ..setProperty('height', '100%')
          ..setProperty('pointer-events', 'none');
        _el = el;
        widget.playback._attach(el, _isCurrent);
      },
    );
  }
}
