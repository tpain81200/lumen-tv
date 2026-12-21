import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;

import 'app_state.dart';
import 'device.dart';
import 'models.dart';
import 'server_api.dart';

/// Favourite channels on the Android TV home screen.
///
/// The Android side (TvHome.kt) publishes them to TvProvider as a preview
/// channel; this side says which channels, what's on now, and hands over logo
/// bytes for the full-screen backdrops. Channels are identified only by a hash
/// of their id ([keyOf]): stream URLs, logins and server addresses never leave
/// the app. Everything is best effort and never blocks the UI.
class TvHome {
  static const _ch = MethodChannel('lumen_tv/tvhome');
  static const max = 12;

  final AppState app;
  final GoRouter router;
  TvHome(this.app, this.router);

  bool _supported = false;
  Timer? _debounce;
  Timer? _ticker;
  String? _lastSent;
  DateTime _lastSentAt = DateTime(2000);
  bool _busy = false, _again = false;
  String? _pendingOpen;
  final Set<String> _artReady = {};
  final Set<String> _artFailed = {};
  final Set<String> _guideAsked = {};
  // ignore: unused_field
  AppLifecycleListener? _lifecycle;

  /// A channel's id on the home screen: stable, short, and safe to publish.
  static String keyOf(String channelId) =>
      sha1.convert(utf8.encode('lumen-channel:$channelId')).toString().substring(0, 16);

  /// Backdrop name: changes when the logo does, so the home screen reloads it.
  static String artIdOf(Channel c) =>
      sha1.convert(utf8.encode('lumen-art:${c.id}|${c.logo}')).toString().substring(0, 24);

  Future<void> start() async {
    if (kIsWeb || !Platform.isAndroid || !Device.isTv) return;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'open' && call.arguments is String) {
        _pendingOpen = call.arguments as String;
        _tryOpen();
      }
      return null;
    });
    try {
      _pendingOpen = await _ch.invokeMethod<String>('takeLaunch');
      _supported = await _ch.invokeMethod<bool>('supported') ?? false;
    } catch (_) {
      _supported = false;
    }
    app.addListener(_changed);
    _lifecycle = AppLifecycleListener(onHide: () => unawaited(_sync(force: true)));
    // "On now" changes over time; the Android side also refreshes every ~30 min while closed.
    _ticker = Timer.periodic(const Duration(minutes: 5), (_) => _changed());
    _tryOpen();
    _changed();
  }

  void dispose() {
    _ticker?.cancel();
    _debounce?.cancel();
    app.removeListener(_changed);
  }

  void _changed() {
    _tryOpen();
    if (!_supported) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), () => unawaited(_sync()));
  }

  /// The home screen asked for a channel: play it full screen, over the guide
  /// (so Back goes to the guide). An unknown id just opens the guide.
  void _tryOpen() {
    final key = _pendingOpen;
    if (key == null) return;
    if (app.signedIn == false) {
      _pendingOpen = null;
      return;
    }
    if (app.signedIn != true || app.library == null) return; // still loading: try again on the next change
    _pendingOpen = null;
    final all = app.channelsFor(AppState.allId);
    final ch = all.where((c) => keyOf(c.id) == key).firstOrNull;
    router.go('/');
    if (ch == null) return;
    final favs = app.channelsFor(AppState.favId);
    app.tune(ch, favs.any((c) => c.id == ch.id) ? favs : all);
    SchedulerBinding.instance.addPostFrameCallback((_) => router.push('/watch'));
    SchedulerBinding.instance.scheduleFrame();
  }

  /// The favourites to publish, in the order the Favourites group shows them.
  @visibleForTesting
  static List<Map<String, Object?>> payload(
      List<Channel> favourites, List<Programme> Function(Channel) guide, DateTime now,
      {String? Function(Channel)? art}) {
    final until = now.add(const Duration(hours: 24));
    return [
      for (final c in favourites.take(max))
        {
          'key': keyOf(c.id),
          'name': c.name,
          if (art?.call(c) != null) 'art': art!(c),
          'progs': [
            for (final p in guide(c)
                .where((p) => p.end.isAfter(now) && p.start.isBefore(until))
                .take(40))
              {
                't': p.title,
                'd': p.description,
                's': p.start.millisecondsSinceEpoch,
                'e': p.end.millisecondsSinceEpoch,
              },
          ],
        },
    ];
  }

  Future<void> _sync({bool force = false}) async {
    if (!_supported) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      final List<Channel> favs;
      if (app.signedIn == false) {
        favs = const []; // signed out: clear the home screen
      } else if (app.signedIn == true && app.library != null) {
        favs = app.channelsFor(AppState.favId).take(max).toList();
      } else {
        return; // loading: keep what's there
      }
      _askGuide(favs);
      await _prepareArt(favs);
      final json = jsonEncode(payload(favs, app.programmesFor, DateTime.now(),
          art: (c) => c.logo != null && _artReady.contains(artIdOf(c)) ? artIdOf(c) : null));
      final now = DateTime.now();
      if (!force && json == _lastSent && now.difference(_lastSentAt) < const Duration(minutes: 5)) {
        return;
      }
      await _ch.invokeMethod('publish', json);
      _lastSent = json;
      _lastSentAt = now;
    } catch (_) {
      // Never let the home screen break the app.
    } finally {
      _busy = false;
      if (_again) {
        _again = false;
        _changed();
      }
    }
  }

  /// Fetch now/next for favourites the list hasn't loaded yet (once each per run).
  void _askGuide(List<Channel> favs) {
    for (final c in favs) {
      if (c.epgId == null || app.programmesFor(c).isNotEmpty || !_guideAsked.add(c.id)) continue;
      unawaited(app.guideFor(c).then((l) {
        if (l.isNotEmpty) _changed();
      }));
    }
  }

  /// Makes sure each favourite with a logo has its backdrop. Logos come from
  /// the same place the app already loads them from; a logo that can't be
  /// loaded gets the Lumen TV backdrop for now and is tried again next launch.
  Future<void> _prepareArt(List<Channel> favs) async {
    final want = <String, Channel>{
      for (final c in favs)
        if (c.logo != null && !_artReady.contains(artIdOf(c)) && !_artFailed.contains(artIdOf(c)))
          artIdOf(c): c,
    };
    if (want.isEmpty) return;
    final missing = {
      ...?(await _ch.invokeMethod<List<Object?>>('missingArt', want.keys.toList()))?.whereType<String>()
    };
    for (final MapEntry(key: id, value: c) in want.entries) {
      if (!missing.contains(id)) {
        _artReady.add(id);
        continue;
      }
      final bytes = await _logo(c.logo!);
      final ok = bytes != null &&
          await _ch.invokeMethod<bool>('makeArt', {'id': id, 'bytes': bytes}) == true;
      (ok ? _artReady : _artFailed).add(id);
    }
  }

  static Future<Uint8List?> _logo(String url) async {
    try {
      final r = await http
          .get(Uri.parse(url), headers: ServerApi.headers)
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200 || r.bodyBytes.isEmpty || r.bodyBytes.length > 4000000) return null;
      return r.bodyBytes;
    } catch (_) {
      return null;
    }
  }
}
