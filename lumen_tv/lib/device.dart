import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show ValueNotifier, kIsWeb;
import 'package:flutter/services.dart';

/// What kind of device the app is on, and the phone's floating video window.
class Device {
  static const _channel = MethodChannel('lumen_tv/device');

  /// An Android TV box (e.g. the Shield): remote control, always landscape.
  static bool isTv = false;

  /// An Android phone or tablet.
  static bool get isPhone => !kIsWeb && Platform.isAndroid && !isTv;

  /// True while the app is a small floating window (picture-in-picture);
  /// the app then shows only the video.
  static final ValueNotifier<bool> inPip = ValueNotifier(false);
  static bool _pipReady = false;

  static Future<void> init() async {
    if (kIsWeb || !Platform.isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'pip') inPip.value = call.arguments == true;
    });
    try {
      isTv = await _channel.invokeMethod<bool>('isTv') ?? false;
    } catch (_) {
      isTv = false;
    }
    if (isTv) {
      await SystemChrome.setPreferredOrientations(
          [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    // Phones turn freely and keep the status bar; the player hides it.
  }

  /// Phones: whether leaving the app (Home, or the home gesture) should keep
  /// the video going in a floating window. True while something plays.
  static void setPipReady(bool ready) {
    if (!isPhone || ready == _pipReady) return;
    _pipReady = ready;
    _channel.invokeMethod('setPipReady', ready).catchError((_) {});
  }

  /// The player's picture-in-picture button.
  static Future<void> enterPip() async {
    if (!isPhone) return;
    try {
      await _channel.invokeMethod('enterPip');
    } catch (_) {}
  }

  /// Full-screen player on a phone: hide the status and navigation bars.
  static void playerOpened() {
    if (isPhone) SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  static void playerClosed() {
    if (isPhone) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }
}
