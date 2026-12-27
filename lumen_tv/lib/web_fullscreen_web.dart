import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// iPhones let only a video fill the screen, in the phone's own player, never
/// the page. These are Safari's names for that.
extension type _AppleVideo._(JSObject _) implements JSObject {
  external bool? get webkitDisplayingFullscreen;
  external void webkitEnterFullscreen();
  external void webkitExitFullscreen();
}

final List<web.HTMLVideoElement> _videos = [];
final List<void Function()> _listeners = [];

void _changed() {
  for (final f in [..._listeners]) {
    f();
  }
}

bool get _pageCan =>
    web.document.documentElement!.has('requestFullscreen') &&
    (web.document as JSObject).getProperty<JSAny?>('fullscreenEnabled'.toJS).dartify() == true;

_AppleVideo? get _shown {
  for (final v in _videos) {
    final a = v as _AppleVideo;
    if (a.webkitDisplayingFullscreen == true) return a;
  }
  return null;
}

bool get browserFullscreen => web.document.fullscreenElement != null || _shown != null;

/// Must be called straight from a tap: browsers refuse it otherwise.
Future<void> setBrowserFullscreen(bool on) async {
  try {
    if (on && !browserFullscreen) {
      if (_pageCan) {
        await web.document.documentElement!.requestFullscreen().toDart;
      } else if (_videos.isNotEmpty) {
        (_videos.last as _AppleVideo).webkitEnterFullscreen();
      }
    } else if (!on && browserFullscreen) {
      final v = _shown;
      if (v != null) {
        v.webkitExitFullscreen();
      } else {
        await web.document.exitFullscreen().toDart;
      }
    }
  } catch (_) {}
}

void onBrowserFullscreenChange(void Function() cb) {
  _listeners.add(cb);
  web.document.addEventListener('fullscreenchange', ((web.Event _) => cb()).toJS);
}

/// Offers [video] for full screen where the page can't have it; the newest one
/// is used. Safari pauses a video when its full screen closes, so [onClosed]
/// is told whether the viewer had already paused it. Returns how to withdraw it.
void Function() offerFullscreenVideo(
    web.HTMLVideoElement video, void Function(bool wasPaused) onClosed) {
  DateTime? pausedAt;
  void on(String name, void Function() f) =>
      video.addEventListener(name, ((web.Event _) => f()).toJS);
  on('pause', () => pausedAt = DateTime.now());
  on('playing', () => pausedAt = null);
  on('webkitbeginfullscreen', _changed);
  on('webkitendfullscreen', () {
    _changed();
    if (!_videos.contains(video)) return;
    final p = pausedAt;
    final wasPaused = p != null && DateTime.now().difference(p) > const Duration(seconds: 1);
    // The pause can also come just after this.
    Future.delayed(const Duration(milliseconds: 400), () {
      if (_videos.contains(video)) onClosed(wasPaused);
    });
  });
  _videos.add(video);
  return () => _videos.remove(video);
}
