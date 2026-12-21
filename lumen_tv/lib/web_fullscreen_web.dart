import 'dart:js_interop';

import 'package:web/web.dart' as web;

bool get browserFullscreen => web.document.fullscreenElement != null;

Future<void> setBrowserFullscreen(bool on) async {
  try {
    if (on && !browserFullscreen) {
      await web.document.documentElement!.requestFullscreen().toDart;
    } else if (!on && browserFullscreen) {
      await web.document.exitFullscreen().toDart;
    }
  } catch (_) {}
}

void onBrowserFullscreenChange(void Function() cb) =>
    web.document.addEventListener('fullscreenchange', ((web.Event _) => cb()).toJS);
