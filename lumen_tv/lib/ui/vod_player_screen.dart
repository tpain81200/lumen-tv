import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../desktop_window.dart';
import '../device.dart';
import '../models.dart' show hm;
import '../vod/vod_data.dart';
import '../vod/vod_player.dart';
import 'tv_widgets.dart';
import 'vod_widgets.dart';

/// Full-screen movie/episode player.
/// OK: play/pause. Left/Right: skip back/forward (hold to go faster; it jumps
/// when you let go). Up: show the bar, then audio, subtitles, next episode.
/// Down: put them away. Back: the same, then close (where you were is saved).
class VodPlayerScreen extends StatefulWidget {
  final VodPlayRequest request;
  const VodPlayerScreen({super.key, required this.request});

  @override
  State<VodPlayerScreen> createState() => _VodPlayerScreenState();
}

class _VodPlayerScreenState extends State<VodPlayerScreen> {
  late final VodPlayer _vp;
  late VodPlayRequest _req = widget.request;
  bool _overlay = true;
  Timer? _hide;
  bool _enteredFullscreen = false;

  // Scrubbing with Left/Right: where it will jump to when you let go.
  Duration? _target;
  int _repeats = 0;
  Timer? _commit;

  // Up next (series): counts down at the end of an episode.
  VodEpisode? _next;
  int _countdown = 0;
  Timer? _countTimer;
  bool _upNextCancelled = false;

  // A brief play/pause/skip flash in the middle.
  IconData? _flash;
  Timer? _flashTimer;

  late final AppState _app;

  @override
  void initState() {
    super.initState();
    _app = AppScope.read(context);
    _vp = VodPlayer(_app.playback, _app.vod!)..addListener(_changed);
    Device.playerOpened();
    unawaited(_vp.open(_req));
    _showOverlay();
  }

  @override
  void dispose() {
    _hide?.cancel();
    _commit?.cancel();
    _countTimer?.cancel();
    _flashTimer?.cancel();
    _vp.removeListener(_changed);
    final app = _app;
    unawaited(_vp.close().then((_) {
      // Give the server a moment to save, then refresh Continue watching.
      Timer(const Duration(milliseconds: 600), () => app.vodWatched.value++);
    }));
    Device.playerClosed();
    if (_enteredFullscreen && DesktopWindow.fullscreen.value) DesktopWindow.setFullscreen(false);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (_vp.ended && _next == null && !_upNextCancelled) _startUpNext();
    // Keep the bar up while paused, failed or loading.
    if (!_vp.playing || _vp.error != null) {
      _hide?.cancel();
      if (!_overlay) _overlay = true;
    } else if (_overlay && _hide == null && _target == null) {
      _scheduleHide();
    }
    setState(() {});
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      _hide = null;
      if (mounted && _vp.playing && _target == null) setState(() => _overlay = false);
    });
  }

  void _showOverlay() {
    setState(() => _overlay = true);
    _scheduleHide();
  }

  void _hideOverlay() {
    _hide?.cancel();
    if (_overlay) setState(() => _overlay = false);
  }

  void _flashIcon(IconData i) {
    _flashTimer?.cancel();
    setState(() => _flash = i);
    _flashTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _flash = null);
    });
  }

  // ---------------------------------------------------------------- actions

  void _togglePause() {
    if (_next != null) {
      _playNext();
      return;
    }
    if (_vp.error != null) {
      unawaited(_vp.open(VodPlayRequest(_req.title,
          episode: _req.episode, details: _req.details, startAt: _vp.position.inSeconds)));
      return;
    }
    _flashIcon(_vp.playing ? Icons.pause_rounded : Icons.play_arrow_rounded);
    _vp.togglePause();
    _showOverlay();
  }

  void _scrub(int direction, {bool repeat = false}) {
    if (_vp.loading) return;
    _repeats = repeat ? _repeats + 1 : 0;
    final step = _repeats > 24 ? 120 : (_repeats > 10 ? 60 : (_repeats > 3 ? 30 : 10));
    var t = (_target ?? _vp.position) + Duration(seconds: step * direction);
    if (t < Duration.zero) t = Duration.zero;
    if (_vp.duration > Duration.zero && t > _vp.duration)
      t = _vp.duration - const Duration(seconds: 3);
    _hide?.cancel();
    _hide = null;
    setState(() {
      _target = t;
      _overlay = true;
    });
    _commit?.cancel();
    _commit = Timer(const Duration(milliseconds: 650), _commitScrub);
  }

  void _commitScrub() {
    final t = _target;
    if (t == null) return;
    unawaited(_vp.seekTo(t));
    setState(() => _target = null);
    _scheduleHide();
  }

  void _startUpNext() {
    final ep = _req.episode;
    final d = _req.details;
    final next = (ep == null || d == null) ? null : d.after(ep.id);
    if (next == null) return;
    _next = next;
    _countdown = 10;
    _countTimer?.cancel();
    _countTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _countdown--);
      if (_countdown <= 0) {
        t.cancel();
        _playNext();
      }
    });
  }

  void _cancelUpNext() {
    _countTimer?.cancel();
    setState(() {
      _next = null;
      _upNextCancelled = true;
    });
  }

  void _playNext([VodEpisode? which]) {
    final next =
        which ?? _next ?? (_req.episode == null ? null : _req.details?.after(_req.episode!.id));
    _countTimer?.cancel();
    if (next == null) return;
    setState(() {
      _next = null;
      _upNextCancelled = false;
      _req = VodPlayRequest(_req.title, episode: next, details: _req.details, startAt: 0);
    });
    unawaited(_vp.open(_req));
    _showOverlay();
  }

  void _close() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  void _back() {
    if (_next != null) {
      _cancelUpNext();
    } else if (_target != null) {
      _commit?.cancel();
      setState(() => _target = null);
    } else if (_overlay) {
      _hideOverlay(); // Back puts the controls away first; then it leaves
    } else {
      _close();
    }
  }

  void _toggleFullscreen() {
    if (!DesktopWindow.canFullscreen) return;
    _enteredFullscreen = true;
    DesktopWindow.toggleFullscreen();
  }

  Future<void> _options() async {
    _hide?.cancel();
    final nextEp = _req.episode == null ? null : _req.details?.after(_req.episode!.id);
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close',
      barrierColor: const Color(0x66000000),
      transitionDuration: Ui.medium,
      transitionBuilder: (c, a, _, child) => SlideTransition(
        position: Tween(begin: const Offset(0, -0.15), end: Offset.zero)
            .animate(CurvedAnimation(parent: a, curve: Ui.ease)),
        child: FadeTransition(opacity: a, child: child),
      ),
      pageBuilder: (c, _, __) => _OptionsPanel(
        player: _vp,
        next: nextEp,
        onNext: nextEp == null
            ? null
            : () {
                Navigator.pop(c);
                _playNext(nextEp);
              },
        onRestart: () {
          Navigator.pop(c);
          unawaited(_vp.seekTo(Duration.zero));
        },
      ),
    );
    if (mounted) _showOverlay();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final k = e.logicalKey;
    final down = e is KeyDownEvent;
    final repeat = e is KeyRepeatEvent;
    if (isOkKey(k) || k == LogicalKeyboardKey.mediaPlayPause || k == LogicalKeyboardKey.space) {
      if (down) _togglePause();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaPlay || k == LogicalKeyboardKey.mediaPause) {
      if (down && (_vp.playing == (k == LogicalKeyboardKey.mediaPause))) _togglePause();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.mediaRewind ||
        k == LogicalKeyboardKey.mediaFastForward) {
      if (_next != null) return KeyEventResult.handled;
      final dir =
          (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind) ? -1 : 1;
      if (down || repeat) _scrub(dir, repeat: repeat);
      return KeyEventResult.handled;
    }
    // Up shows the controls; Up again (with them showing) opens audio and
    // subtitles. Down puts the controls away.
    if (k == LogicalKeyboardKey.arrowUp) {
      if (down) _overlay ? unawaited(_options()) : _showOverlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.info) {
      if (down) _showOverlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      if (down) _hideOverlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.contextMenu) {
      if (down) unawaited(_options());
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackNext) {
      if (down) _playNext();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyF || k == LogicalKeyboardKey.f11) {
      if (down) _toggleFullscreen();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.backspace) {
      if (!down) return KeyEventResult.handled;
      if (k == LogicalKeyboardKey.escape && DesktopWindow.fullscreen.value) {
        DesktopWindow.setFullscreen(false);
      } else {
        _back();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---------------------------------------------------------------- view

  @override
  Widget build(BuildContext context) {
    final compact = isCompact(context);
    return PopScope(
      canPop: _next == null && _target == null && !_overlay,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          autofocus: true,
          onKeyEvent: _onKey,
          child: MouseRegion(
            // The pointer goes away with the controls; moving it brings both back.
            cursor: _overlay ? MouseCursor.defer : SystemMouseCursors.none,
            onHover: (e) {
              if (e.kind != PointerDeviceKind.mouse || e.delta == Offset.zero) return;
              if (!_overlay) {
                _showOverlay();
              } else if (_target == null) {
                _scheduleHide();
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _overlay ? setState(() => _overlay = false) : _showOverlay(),
              onDoubleTap: DesktopWindow.canFullscreen && !compact ? _toggleFullscreen : null,
              child: Stack(fit: StackFit.expand, children: [
                _vp.view(),
                if ((_vp.loading || _vp.buffering) && _vp.error == null && _next == null)
                  const Center(
                    child: SizedBox(
                        width: 52, height: 52, child: CircularProgressIndicator(strokeWidth: 3)),
                  ),
                if (_flash != null)
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(18),
                      decoration:
                          const BoxDecoration(color: Color(0x80000000), shape: BoxShape.circle),
                      child: Icon(_flash, size: 56),
                    ),
                  ),
                if (_vp.error != null) Center(child: _errorCard(_vp.error!)),
                IgnorePointer(
                  ignoring: !_overlay,
                  child: AnimatedOpacity(
                    opacity: _overlay ? 1 : 0,
                    duration: Ui.medium,
                    child: Stack(fit: StackFit.expand, children: [_top(compact), _bottom(compact)]),
                  ),
                ),
                if (_next != null)
                  Positioned(
                      right: compact ? 16 : 48, bottom: compact ? 110 : 150, child: _upNext()),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _top(bool compact) {
    final ep = _req.episode;
    return Align(
      alignment: Alignment.topCenter,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(compact ? 12 : 48, compact ? 12 : 36, compact ? 12 : 48, 60),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xCC000000), Color(0x00000000)],
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (pointerUi || Device.isPhone)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: ExcludeFocus(
                  child: IconButton.filledTonal(
                    tooltip: 'Back (Esc)',
                    onPressed: _close,
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                ),
              ),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_req.title.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Ui.title.copyWith(fontSize: compact ? 20 : 28)),
                if (ep != null) ...[
                  const SizedBox(height: 4),
                  Text('${ep.label}  ·  ${ep.title}', style: Ui.body.copyWith(color: Ui.text)),
                ],
              ]),
            ),
            if (!compact)
              Text(hm(DateTime.now()), style: Ui.heading.copyWith(fontWeight: FontWeight.w500)),
          ]),
        ),
      ),
    );
  }

  Widget _bottom(bool compact) {
    final dur = _vp.duration;
    final pos = _target ?? _vp.position;
    final hasDur = dur > Duration.zero;
    final frac = hasDur ? (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0) : 0.0;
    final playedFrac =
        hasDur ? (_vp.position.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0) : 0.0;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.fromLTRB(compact ? 16 : 48, 80, compact ? 16 : 48, compact ? 18 : 40),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x00000000), Color(0xE6000000)],
          ),
        ),
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            LayoutBuilder(builder: (context, c) {
              final w = c.maxWidth;
              void seekAt(double x) {
                if (!hasDur) return;
                unawaited(_vp.seekTo(dur * (x / w).clamp(0.0, 1.0)));
                _showOverlay();
              }

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => seekAt(d.localPosition.dx),
                onHorizontalDragUpdate: (d) =>
                    setState(() => _target = dur * (d.localPosition.dx / w).clamp(0.0, 1.0)),
                onHorizontalDragEnd: (_) => _commitScrub(),
                child: SizedBox(
                  height: 44,
                  child: Stack(clipBehavior: Clip.none, alignment: Alignment.centerLeft, children: [
                    Container(
                      height: 5,
                      decoration: BoxDecoration(
                          color: const Color(0x40FFFFFF), borderRadius: BorderRadius.circular(5)),
                    ),
                    FractionallySizedBox(
                      widthFactor: playedFrac,
                      child: Container(
                        height: 5,
                        decoration:
                            BoxDecoration(color: Ui.accent, borderRadius: BorderRadius.circular(5)),
                      ),
                    ),
                    if (hasDur)
                      Positioned(
                        left: (w * frac - 9).clamp(-9.0, w - 9),
                        child: AnimatedContainer(
                          duration: Ui.fast,
                          width: _target != null ? 20 : 16,
                          height: _target != null ? 20 : 16,
                          decoration: BoxDecoration(
                            color: Ui.text,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(color: Ui.accent.withValues(alpha: 0.6), blurRadius: 14)
                            ],
                          ),
                        ),
                      ),
                    if (_target != null && hasDur)
                      Positioned(
                        left: (w * frac - 44).clamp(0.0, w - 88),
                        top: -36,
                        child: Container(
                          width: 88,
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          decoration:
                              BoxDecoration(color: Ui.text, borderRadius: BorderRadius.circular(8)),
                          child: Text(clock(pos.inSeconds),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  color: Ui.bg, fontWeight: FontWeight.w800, fontSize: 15)),
                        ),
                      ),
                  ]),
                ),
              );
            }),
            const SizedBox(height: 6),
            Row(children: [
              ExcludeFocus(
                child: IconButton(
                  iconSize: 34,
                  tooltip: _vp.playing ? 'Pause (OK)' : 'Play (OK)',
                  onPressed: _togglePause,
                  icon: Icon(_vp.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                ),
              ),
              if (pointerUi || Device.isPhone) ...[
                ExcludeFocus(
                  child: IconButton(
                      tooltip: 'Back 10 seconds',
                      onPressed: () =>
                          unawaited(_vp.seekTo(_vp.position - const Duration(seconds: 10))),
                      icon: const Icon(Icons.replay_10_rounded)),
                ),
                ExcludeFocus(
                  child: IconButton(
                      tooltip: 'Forward 30 seconds',
                      onPressed: () =>
                          unawaited(_vp.seekTo(_vp.position + const Duration(seconds: 30))),
                      icon: const Icon(Icons.forward_30_rounded)),
                ),
              ],
              const SizedBox(width: 8),
              Text(clock(pos.inSeconds), style: Ui.label),
              Text(hasDur ? '  /  ${clock(dur.inSeconds)}' : '',
                  style: Ui.label.copyWith(color: Ui.dim)),
              const Spacer(),
              if (!compact && hasDur)
                Text('Ends at ${hm(DateTime.now().add(dur - pos))}',
                    style: Ui.caption.copyWith(fontSize: 14)),
              const SizedBox(width: 12),
              ExcludeFocus(
                child: IconButton(
                  tooltip: 'Audio, subtitles and more (Up)',
                  onPressed: _options,
                  icon: const Icon(Icons.tune_rounded),
                ),
              ),
              if (DesktopWindow.canFullscreen)
                ExcludeFocus(
                  child: ValueListenableBuilder<bool>(
                    valueListenable: DesktopWindow.fullscreen,
                    builder: (context, fs, _) => IconButton(
                      tooltip: 'Full screen (F)',
                      onPressed: _toggleFullscreen,
                      icon: Icon(fs ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded),
                    ),
                  ),
                ),
            ]),
            if (!pointerUi && !compact)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                    'OK  play / pause      ◀ ▶  skip (hold to go faster)      ▲  audio & subtitles',
                    style: Ui.caption),
              ),
          ]),
        ),
      ),
    );
  }

  Widget _upNext() {
    final n = _next!;
    return Container(
      width: 420,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xEE0F131B),
        borderRadius: BorderRadius.circular(Ui.rLg),
        border: Border.all(color: Ui.lineStrong),
        boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 30)],
      ),
      child: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(Ui.rSm),
          child: SizedBox(width: 150, height: 84, child: Artwork(n.still, cacheWidth: 320)),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('UP NEXT · ${n.label}', style: Ui.overline.copyWith(color: Ui.accentBright)),
            const SizedBox(height: 4),
            Text(n.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: Ui.label),
            const SizedBox(height: 8),
            Text('Starts in $_countdown s  ·  OK to play now  ·  Back to stay',
                style: Ui.caption.copyWith(fontSize: 12)),
          ]),
        ),
      ]),
    );
  }

  Widget _errorCard(String error) => Container(
        constraints: const BoxConstraints(maxWidth: 560),
        padding: const EdgeInsets.all(24),
        margin: const EdgeInsets.symmetric(horizontal: 24),
        decoration: BoxDecoration(
          color: const Color(0xEE0F131B),
          borderRadius: BorderRadius.circular(Ui.rLg),
          border: Border.all(color: Ui.lineStrong),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.error_outline_rounded, size: 40, color: Ui.warn),
          const SizedBox(height: 10),
          const Text('This isn\'t playing', style: Ui.heading),
          const SizedBox(height: 6),
          Text(error, textAlign: TextAlign.center, style: Ui.body),
          const SizedBox(height: 14),
          const Text('OK to try again  ·  Back to close', style: Ui.caption),
        ]),
      );
}

/// Audio, subtitles, next episode, start over: slides in from the right.
class _OptionsPanel extends StatefulWidget {
  final VodPlayer player;
  final VodEpisode? next;
  final VoidCallback? onNext;
  final VoidCallback onRestart;
  const _OptionsPanel({required this.player, this.next, this.onNext, required this.onRestart});

  @override
  State<_OptionsPanel> createState() => _OptionsPanelState();
}

class _OptionsPanelState extends State<_OptionsPanel> {
  @override
  void initState() {
    super.initState();
    widget.player.addListener(_up);
  }

  @override
  void dispose() {
    widget.player.removeListener(_up);
    super.dispose();
  }

  void _up() {
    if (mounted) setState(() {});
  }

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 10, 0),
        child: Center(child: Text(title.toUpperCase(), style: Ui.overline)),
      );

  Widget _choice(String label, bool on, VoidCallback onSelect,
          {bool autofocus = false, IconData? icon}) =>
      Padding(
        padding: const EdgeInsets.only(right: 8),
        child: FocusTile(
          autofocus: autofocus,
          onSelect: onSelect,
          radius: 999,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null || on) ...[
              Icon(icon ?? Icons.check_rounded, size: 20, color: on ? Ui.accentBright : Ui.dim),
              const SizedBox(width: 8),
            ],
            Text(label, style: Ui.label.copyWith(color: on ? Ui.text : Ui.dim)),
          ]),
        ),
      );

  /// Down or Back closes the strip; Left/Right move along it.
  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    final k = e.logicalKey;
    final close = k == LogicalKeyboardKey.arrowDown ||
        k == LogicalKeyboardKey.escape ||
        k == LogicalKeyboardKey.goBack ||
        k == LogicalKeyboardKey.backspace;
    if (!close)
      return k == LogicalKeyboardKey.arrowUp ? KeyEventResult.handled : KeyEventResult.ignored;
    if (e is KeyDownEvent) Navigator.maybePop(context);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.player;
    final items = <Widget>[
      if (widget.next != null)
        _choice('Next episode · ${widget.next!.label}', false, widget.onNext!,
            autofocus: true, icon: Icons.skip_next_rounded),
      _choice('Start over', false, widget.onRestart,
          autofocus: widget.next == null && !p.canPickTracks, icon: Icons.replay_rounded),
      if (p.canPickTracks && p.audioTracks.length > 1) ...[
        _section('Audio'),
        for (final (i, (id, name)) in p.audioTracks.indexed)
          _choice(name, p.audioId == id, () => p.setAudio(id),
              autofocus: widget.next == null && i == 0 && p.audioId == null),
      ],
      if (p.canPickTracks) ...[
        _section('Subtitles'),
        _choice('Off', p.subtitleId == null, () => p.setSubtitle(null)),
        for (final (id, name) in p.subtitleTracks)
          _choice(name, p.subtitleId == id, () => p.setSubtitle(id)),
        if (p.subtitleTracks.isEmpty)
          const Center(child: Text('None in this one', style: Ui.caption)),
      ],
    ];
    return Align(
      alignment: Alignment.topCenter,
      child: Material(
        color: Colors.transparent,
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onKey,
          child: Container(
            width: double.infinity,
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
            decoration: BoxDecoration(
              color: Ui.panel.withValues(alpha: 0.97),
              borderRadius: BorderRadius.circular(Ui.rXl),
              border: Border.all(color: Ui.line),
            ),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    const Text('Playback', style: Ui.heading),
                    const Spacer(),
                    Text('Down or Back to close', style: Ui.caption),
                  ]),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 52,
                    child: ListView(
                        scrollDirection: Axis.horizontal, clipBehavior: Clip.none, children: items),
                  ),
                ]),
          ),
        ),
      ),
    );
  }
}
