import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../playback.dart';
import '../server_api.dart';
import '../sources/net.dart';
import 'vod_data.dart';

/// Plays a movie or episode in the app's one video player (mpv), which it
/// borrows from live TV for as long as it is open. mpv reads the file through
/// the server (or straight from the provider), so seeking is instant.
class VodPlayer extends ChangeNotifier {
  final Playback live;
  final VodRepo repo;
  late final Player _p = live.lend();
  late final VideoController _video = live.video;
  final List<StreamSubscription<Object?>> _subs = [];
  Timer? _ping;
  Timer? _save;
  int _token = 0;
  AppLifecycleListener? _life;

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
  String? subtitleId; // null: off

  List<AudioTrack> _audio = const [];
  List<SubtitleTrack> _subsList = const [];

  VodPlayer(this.live, this.repo) {
    _subs.addAll([
      _p.stream.position.listen((d) {
        if (loading) return;
        final changed = d.inSeconds != position.inSeconds;
        position = d;
        if (changed) notifyListeners();
      }),
      _p.stream.duration.listen((d) {
        if (d > Duration.zero) {
          duration = d;
          notifyListeners();
        }
      }),
      _p.stream.playing.listen((p) {
        playing = p;
        if (!p) _saveNow();
        notifyListeners();
      }),
      _p.stream.buffering.listen((b) {
        buffering = b;
        notifyListeners();
      }),
      _p.stream.completed.listen((done) {
        if (!done || loading || request == null) return;
        ended = true;
        _saveNow(finished: true);
        notifyListeners();
      }),
      _p.stream.error.listen((e) {
        if (loading || request == null) return;
        error = 'Playback stopped ($e).';
        notifyListeners();
      }),
      _p.stream.tracks.listen((t) {
        _audio = [
          for (final a in t.audio)
            if (a.id != 'auto' && a.id != 'no') a
        ];
        _subsList = [
          for (final s in t.subtitle)
            if (s.id != 'auto' && s.id != 'no') s
        ];
        audioTracks = [
          for (final (i, a) in _audio.indexed) (a.id, _name(a.title, a.language, a.channels, i))
        ];
        subtitleTracks = [
          for (final (i, s) in _subsList.indexed) (s.id, _name(s.title, s.language, null, i))
        ];
        notifyListeners();
      }),
      _p.stream.track.listen((t) {
        audioId = t.audio.id;
        subtitleId = (t.subtitle.id == 'no' || t.subtitle.id == 'auto') ? null : t.subtitle.id;
        notifyListeners();
      }),
    ]);
    // Leaving the app pauses and remembers the place.
    _life = AppLifecycleListener(onHide: () {
      if (playing) unawaited(_p.pause());
      _saveNow();
    });
  }

  static String _name(String? title, String? lang, String? channels, int i) {
    final parts = [
      if (title != null && title.trim().isNotEmpty) title.trim(),
      if (lang != null && lang.isNotEmpty && lang != 'und') lang.toUpperCase(),
      if (channels != null && channels.isNotEmpty) channels,
    ];
    return parts.isEmpty ? 'Track ${i + 1}' : parts.join(' · ');
  }

  Widget view({BoxFit fit = BoxFit.contain}) =>
      Video(controller: _video, controls: NoVideoControls, fit: fit);

  Future<void> open(VodPlayRequest r) async {
    final token = ++_token;
    _saveNow();
    request = r;
    loading = true;
    ended = false;
    error = null;
    playing = false;
    position = Duration(seconds: r.startAt);
    final known = r.episode?.length ?? (r.details?.dur ?? r.details?.duration ?? 0);
    duration = Duration(seconds: known);
    notifyListeners();
    try {
      final s = await repo.play(r, clientId: live.clientId);
      if (token != _token) return;
      await _p.open(Media(s.url,
          httpHeaders: s.headers, start: r.startAt > 5 ? Duration(seconds: r.startAt) : null));
      if (token != _token) return;
      await _p.setSubtitleTrack(live.subtitlesOn ? SubtitleTrack.auto() : SubtitleTrack.no());
      loading = false;
      _ping?.cancel();
      _ping = Timer.periodic(const Duration(seconds: 10), (_) => repo.ping(live.clientId));
      _save?.cancel();
      _save = Timer.periodic(const Duration(seconds: 15), (_) {
        if (playing) _saveNow();
      });
    } on VodBusy catch (e) {
      if (token == _token) error = '$e';
    } on NeedsLogin {
      if (token == _token) error = 'You have been signed out. Sign in again from the menu.';
    } catch (e) {
      if (token == _token) error = describeError(e);
    } finally {
      if (token == _token) {
        loading = false;
        notifyListeners();
      }
    }
  }

  void togglePause() {
    if (ended) {
      seekTo(Duration.zero);
      unawaited(_p.play());
      return;
    }
    unawaited(_p.playOrPause());
  }

  void pause() => unawaited(_p.pause());

  Future<void> seekTo(Duration t) async {
    final max = duration > Duration.zero ? duration - const Duration(seconds: 2) : t;
    final to = t < Duration.zero ? Duration.zero : (t > max ? max : t);
    ended = false;
    position = to;
    notifyListeners();
    await _p.seek(to);
  }

  void setAudio(String id) {
    final t = _audio.where((a) => a.id == id).firstOrNull;
    if (t != null) unawaited(_p.setAudioTrack(t));
  }

  void setSubtitle(String? id) {
    final t = id == null ? null : _subsList.where((s) => s.id == id).firstOrNull;
    unawaited(_p.setSubtitleTrack(t ?? SubtitleTrack.no()));
  }

  bool get canPickTracks => true;

  void _saveNow({bool finished = false}) {
    final r = request;
    if (r == null || loading) return;
    final d = duration.inSeconds;
    final p = finished ? d : position.inSeconds;
    if (p < 5 && !finished) return;
    unawaited(repo.saveProgress(r, p, d));
  }

  /// Closing the player: remember the place and give the player back.
  Future<void> close() async {
    _token++;
    _saveNow();
    _ping?.cancel();
    _save?.cancel();
    _life?.dispose();
    for (final s in _subs) {
      await s.cancel();
    }
    request = null;
    live.giveBack(); // also tells the server this device left
  }
}
