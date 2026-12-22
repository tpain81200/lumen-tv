import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'server_api.dart';
import 'sources/net.dart' show userAgent;

String _savedClientId = '';

/// Gives this device a lasting id, so the server can tell its viewers apart.
Future<void> preparePlayback(SharedPreferences prefs) async {
  const key = 'clientId';
  final saved = prefs.getString(key);
  if (saved != null && RegExp(r'^[0-9a-f]{32}$').hasMatch(saved)) {
    _savedClientId = saved;
    return;
  }
  final r = Random.secure();
  _savedClientId =
      List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  await prefs.setString(key, _savedClientId);
}

/// The one player in the app (mpv). It asks the Lumen TV server to start a
/// channel (the server fetches it from the provider through the VPN and
/// repackages it), then plays the server's stream. The guide's preview and
/// the full-screen player show this same player, so moving between them
/// never interrupts playback.
class Playback extends ChangeNotifier {
  final Player player = Player(
    configuration: const PlayerConfiguration(bufferSize: 32 * 1024 * 1024),
  );
  late final VideoController video = VideoController(player);

  Channel? current;

  /// The channel list zapping moves through (the group it was tuned from).
  List<Channel> list = const [];
  bool buffering = false;
  String? error;

  /// When false, any subtitle/caption track mpv picks is switched off.
  bool subtitlesOn = false;

  /// Set when another viewer is on a different channel (the account allows one stream).
  String? busyChannelId;

  /// Browser-only (autoplay blocking); always false here.
  bool needsTap = false;

  /// A short message (e.g. "someone else is watching X") shown for a few
  /// seconds while the current channel keeps playing.
  String? notice;
  Timer? _noticeTimer;

  /// Looks up a channel name for messages (set by AppState).
  String Function(String id)? channelName;

  String get clientId => _savedClientId;

  /// Signed in straight to a provider: channels are opened at their own
  /// address, without asking the Lumen TV server.
  bool direct = false;

  int _token = 0;
  String? _startingId; // channel whose start request is in flight

  /// The channel being started (asked of the server, not playing yet).
  String? get startingId => _startingId;
  int _retries = 0;
  Channel? _suspended;

  void resume() {}

  /// A movie is using the player (see VodPlayer): live-TV handling is off.
  bool lent = false;

  /// Hands the player to a movie: stops the channel and frees the stream.
  Player lend() {
    stop();
    _suspended = null;
    lent = true;
    return player;
  }

  /// The movie is done with the player: tell the server this device left,
  /// or start the channel someone picked meanwhile (e.g. from the home screen).
  void giveBack() {
    if (!lent) return;
    lent = false;
    final next = _afterLend;
    _afterLend = null;
    if (!subtitlesOn) unawaited(player.setSubtitleTrack(SubtitleTrack.no()));
    if (next != null) {
      // The server swaps the movie for the channel; no need to leave first.
      unawaited(player.stop());
      play(next.$1, next.$2);
    } else {
      stop();
    }
  }

  (Channel, List<Channel>)? _afterLend;
  bool get hasPending => _afterLend != null;

  /// The video surface. Several can exist (guide preview + full screen);
  /// they all show this one player.
  Widget view({BoxFit fit = BoxFit.contain}) =>
      Video(controller: video, controls: NoVideoControls, fit: fit);

  Playback() {
    player.stream.buffering.listen((b) {
      if (lent) return;
      buffering = b;
      notifyListeners();
    });
    player.stream.playing.listen((p) {
      if (p && !lent) {
        _retries = 0;
        if (error != null) {
          error = null;
          notifyListeners();
        }
      }
    });
    // mpv auto-selects subtitle tracks per stream; enforce the user's choice.
    player.stream.track.listen((t) {
      if (!lent && !subtitlesOn && t.subtitle != SubtitleTrack.no()) {
        player.setSubtitleTrack(SubtitleTrack.no());
      }
    });
    player.stream.error.listen((e) {
      if (!lent) _streamDied('The stream stopped ($e).');
    });
    // A live stream only "ends" when the server stopped it (channel changed
    // elsewhere, server restarted): ask for it again.
    player.stream.completed.listen((done) {
      if (done && !lent) _streamDied('The stream ended.');
    });
  }

  int get index {
    final c = current;
    return c == null ? -1 : list.indexWhere((x) => x.id == c.id);
  }

  void setSubtitles(bool on) {
    subtitlesOn = on;
    player.setSubtitleTrack(on ? SubtitleTrack.auto() : SubtitleTrack.no());
    notifyListeners();
  }

  void play(Channel ch, List<Channel> within) {
    if (lent) {
      _afterLend = (ch, within);
      return;
    }
    list = within;
    if (current?.id == ch.id && error == null) {
      notifyListeners();
      return;
    }
    if (_startingId == ch.id) return; // pressed twice: already starting
    // Keep the current channel playing until the new one has actually started.
    _startingId = ch.id;
    busyChannelId = null;
    buffering = true;
    _retries = 0;
    _showNotice(null);
    _watch(ch, ++_token);
  }

  /// Stops playing and tells the server this device has left.
  void stop() {
    _token++;
    _startingId = null;
    current = null;
    buffering = false;
    error = null;
    player.stop();
    unawaited(_leave());
    notifyListeners();
  }

  /// The app went to the background: free the stream.
  void suspend() {
    final c = current;
    if (c == null) return;
    stop();
    _suspended = c;
  }

  /// Back in the app: start the channel that was playing.
  void wake() {
    if (lent) return;
    final c = _suspended;
    _suspended = null;
    if (c != null && current == null) play(c, list);
  }

  void _showNotice(String? text) {
    _noticeTimer?.cancel();
    notice = text;
    if (text != null) {
      _noticeTimer = Timer(const Duration(seconds: 8), () {
        notice = null;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  void _streamDied(String message) {
    final c = current;
    if (c == null || _startingId != null) return;
    if (_retries++ < 3) {
      _startingId = c.id;
      _watch(c, _token, retry: true);
    } else {
      buffering = false;
      error = message;
      notifyListeners();
    }
  }

  Future<void> _watch(Channel ch, int token, {bool retry = false}) async {
    if (direct) return _watchDirect(ch, token);
    try {
      final res = await http
          .post(
            ServerApi.url('/api/watch'),
            headers: {...ServerApi.headers, 'content-type': 'application/json'},
            body: jsonEncode({'channelId': ch.id, 'clientId': clientId}),
          )
          .timeout(const Duration(seconds: 45));
      if (token != _token) return;
      _startingId = null;
      final body =
          res.body.isEmpty ? <String, dynamic>{} : jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200) {
        current = ch;
        error = null;
        await player.open(
            Media(ServerApi.url(body['url'] as String).toString(), httpHeaders: ServerApi.headers));
        if (!subtitlesOn) unawaited(player.setSubtitleTrack(SubtitleTrack.no()));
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
        message = 'You have been signed out. Sign in again from the menu.';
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

  Future<void> _watchDirect(Channel ch, int token) async {
    _startingId = null;
    current = ch;
    error = null;
    try {
      await player.open(Media(ch.url, httpHeaders: const {'User-Agent': userAgent}));
      if (token != _token) return;
      if (!subtitlesOn) unawaited(player.setSubtitleTrack(SubtitleTrack.no()));
    } catch (e) {
      if (token != _token) return;
      buffering = false;
      error = 'The channel could not be started.';
    }
    notifyListeners();
  }

  /// The new channel didn't start. If something is still playing, keep it and
  /// say why briefly; if the stream we were on died, show it as an error.
  void _refused(String message, bool retry) {
    buffering = false;
    if (retry) {
      player.stop();
      error = message;
    } else {
      _showNotice(message);
    }
    notifyListeners();
  }

  Future<void> _leave() async {
    if (direct) return;
    try {
      await http
          .post(ServerApi.url('/api/leave'),
              headers: {...ServerApi.headers, 'content-type': 'application/json'},
              body: jsonEncode({'clientId': clientId}))
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }
}
