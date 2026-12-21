import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'web_fullscreen.dart';

/// Linux window control (see linux/runner/my_application.cc). No-op elsewhere.
class DesktopWindow {
  static const _ch = MethodChannel('lumen_tv/window');
  static final maximized = ValueNotifier(false);
  static final fullscreen = ValueNotifier(false);

  static bool get supported => !kIsWeb && Platform.isLinux;

  /// Full screen works in the Linux app and in browsers.
  static bool get canFullscreen => kIsWeb || supported;

  static Future<void> init() async {
    if (kIsWeb) {
      onBrowserFullscreenChange(() => fullscreen.value = browserFullscreen);
      return;
    }
    if (!supported) return;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'state') _apply(call.arguments);
    });
    try {
      _apply(await _ch.invokeMethod('getState'));
    } catch (_) {}
  }

  static void _apply(dynamic m) {
    if (m is! Map) return;
    maximized.value = m['maximized'] == true;
    fullscreen.value = m['fullscreen'] == true;
  }

  static Future<void> setFullscreen(bool on) async {
    if (kIsWeb) return setBrowserFullscreen(on);
    if (supported) await _ch.invokeMethod('setFullscreen', on);
  }

  static Future<void> toggleFullscreen() => setFullscreen(!fullscreen.value);

  static Future<void> toggleMaximize() async {
    if (supported) await _ch.invokeMethod('toggleMaximize');
  }

  /// Starts a window move; call while the mouse button is held.
  static Future<void> startDrag() async {
    if (supported) await _ch.invokeMethod('startDrag');
  }
}
