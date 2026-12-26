import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../desktop_window.dart';
import '../device.dart';
import '../live_window.dart';
import '../models.dart';
import '../playback.dart';
import 'quick_guide.dart';
import 'tv_widgets.dart';

/// Full-screen view of the shared player.
/// OK shows the info bar, then pauses and plays; Left/Right go back and
/// forward (hold to go faster); Up/Down or CH+/CH- zap through the current
/// group; holding OK (or ≡) opens the quick guide. Back returns to where you
/// were and the channel keeps playing there. Computers: Space pauses, G is the
/// quick guide, L the last channel, digits a channel number, F, F11 or
/// double-click full screen; Escape leaves full screen first.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  Timer? _hideTimer;
  Timer? _zapTimer;
  bool _overlay = true;
  DateTime _shownAt = DateTime.now();
  Timer? _tick; // keeps the bar's times moving
  Timer? _okHold;
  bool _okDown = false;
  bool _quick = false; // the quick guide is open
  final _quickKey = GlobalKey<QuickGuideState>();

  /// Where Left/Right have got to (how far behind live), before going there.
  Duration? _skipTo;
  Timer? _skipTimer;
  int _skips = 0;

  String _digits = '';
  Timer? _digitTimer;

  int? _pending; // index being zapped to, before it is tuned
  List<Programme> _guide = const [];
  String? _guideFor;
  bool _enteredFullscreen = false;

  AppState get _app => AppScope.read(context);
  Playback get _pb => _app.playback;

  /// The channel the info bar describes: the one you're flicking to, then
  /// the one the server is starting, then the one playing. If a start fails
  /// it falls back to what's playing, so name and programme always match.
  Channel? get _shown {
    final i = _pending;
    if (i != null && i < _pb.list.length) return _pb.list[i];
    final starting = _pb.startingId;
    if (starting != null) {
      final c = _pb.list.where((c) => c.id == starting).firstOrNull;
      if (c != null) return c;
    }
    return _pb.current;
  }

  /// Programmes for [ch] only: never another channel's while its own load.
  List<Programme> _programmesOf(Channel ch) {
    if (ch.id != _guideFor) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(_loadGuide);
      });
      return _app.programmesFor(ch);
    }
    return _guide;
  }

  // Vertical swipes on the video change channel, but not ones that start at
  // the top or bottom edge: those are the phone's own gestures (going home,
  // pulling down notifications).
  bool _swipeFromEdge = false;

  @override
  void initState() {
    super.initState();
    Device.playerOpened();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showOverlay();
      _loadGuide();
    });
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && (_overlay || _quick)) setState(() {});
    });
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _zapTimer?.cancel();
    _tick?.cancel();
    _okHold?.cancel();
    _skipTimer?.cancel();
    _digitTimer?.cancel();
    Device.playerClosed();
    if (_enteredFullscreen && DesktopWindow.fullscreen.value) {
      DesktopWindow.setFullscreen(false);
    }
    super.dispose();
  }

  void _loadGuide() {
    final ch = _shown;
    if (ch == null || ch.id == _guideFor) return;
    _guideFor = ch.id;
    _guide = _app.programmesFor(ch);
    _app.guideFor(ch).then((g) {
      if (mounted && _shown?.id == ch.id) setState(() => _guide = g);
    });
  }

  void _zap(int delta) {
    final list = _pb.list;
    if (list.isEmpty) return;
    final n = list.length;
    // Count from the channel on the info bar: the one you're flicking to, or
    // the one still starting, not the one that was playing before.
    final shown = _shown;
    final at = shown == null ? -1 : list.indexWhere((c) => c.id == shown.id);
    final base = _pending ?? (at >= 0 ? at : (_pb.index < 0 ? 0 : _pb.index));
    setState(() => _pending = (base + delta + n) % n);
    _showOverlay();
    _loadGuide();
    // Debounce so holding the key doesn't open every stream on the way.
    _zapTimer?.cancel();
    _zapTimer = Timer(const Duration(milliseconds: 450), () {
      final i = _pending;
      if (i == null || !mounted) return;
      _app.tune(list[i], list);
      setState(() => _pending = null);
    });
  }

  void _showOverlay() {
    if (!_overlay) _shownAt = DateTime.now();
    if (!_overlay) unawaited(_pb.refreshWindow());
    setState(() => _overlay = true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted) return;
      // Paused: the bar stays, so it's clear why nothing moves.
      if (_pb.paused) return _scheduleHide();
      setState(() => _overlay = false);
    });
  }

  // ------------------------------------------------------- pause and rewind

  void _togglePause() {
    if (_pb.needsTap) {
      _pb.resume();
    } else {
      _pb.togglePause();
    }
    _showOverlay();
  }

  /// Back (-1) or forward (1): 10 seconds a press, more when held. The
  /// picture follows when the pressing stops.
  void _skip(int dir) {
    final max = _pb.rewindable;
    final at = _skipTo ?? _pb.behind;
    _showOverlay();
    if (_pb.current == null || _pb.startingId != null || max == Duration.zero) return;
    if (dir > 0 && _skipTo == null && _pb.atLive) return; // nothing after live
    final step = Duration(seconds: ++_skips > 12 ? 60 : (_skips > 5 ? 30 : 10));
    var to = dir < 0 ? at + step : at - step;
    if (to > max) to = max;
    if (to < LiveWindow.liveSlack && dir > 0) to = Duration.zero;
    // One press back from live has to get past what still counts as live.
    if (dir < 0 && to < LiveWindow.liveSlack && max >= LiveWindow.liveSlack) {
      to = LiveWindow.liveSlack;
    }
    setState(() => _skipTo = to);
    _skipTimer?.cancel();
    _skipTimer = Timer(const Duration(milliseconds: 500), () {
      final to = _skipTo;
      _skips = 0;
      if (!mounted || to == null) return;
      setState(() => _skipTo = null);
      _pb.seekBehind(to);
    });
  }

  void _seekTo(Duration behind) {
    _pb.seekBehind(behind);
    _showOverlay();
  }

  // -------------------------------------- quick guide, last channel, numbers

  void _openQuick() {
    if (_app.library == null) return;
    _hideTimer?.cancel();
    setState(() {
      _quick = true;
      _overlay = false;
    });
  }

  void _closeQuick() => setState(() => _quick = false);

  void _tune(Channel ch, List<Channel> list) {
    _app.tune(ch, list);
    _showOverlay();
    _loadGuide();
  }

  void _lastChannel() {
    final ch = _app.lastChannel;
    if (ch == null) return _showOverlay();
    _tune(ch, _pb.list.any((c) => c.id == ch.id) ? _pb.list : _app.channelsFor(ch.categoryId));
  }

  void _digit(int d) {
    _digitTimer?.cancel();
    setState(() => _digits = (_digits.length >= 5 ? '' : _digits) + '$d');
    _digitTimer = Timer(const Duration(milliseconds: 1500), () {
      final n = int.tryParse(_digits);
      if (!mounted) return;
      setState(() => _digits = '');
      final all = _app.channelsFor(AppState.allId);
      final ch = _pb.list.where((c) => c.number == n).firstOrNull ??
          all.where((c) => c.number == n).firstOrNull;
      if (ch == null) return;
      _tune(ch, _pb.list.any((c) => c.id == ch.id) ? _pb.list : all);
    });
  }

  void _toggleOverlay() {
    if (_quick) return _closeQuick();
    if (_pb.needsTap) {
      _pb.resume();
      _showOverlay();
      return;
    }
    // A tap right after the controls appeared means "show", not "hide"
    // (phone browsers can report one tap as two events).
    if (_overlay && DateTime.now().difference(_shownAt) > const Duration(milliseconds: 600)) {
      _hideTimer?.cancel();
      setState(() => _overlay = false);
    } else {
      _showOverlay();
    }
  }

  /// Back to where you came from; after a page reload there is no history, so go to the guide.
  void _close() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  void _toggleFullscreen() {
    if (!DesktopWindow.canFullscreen) return;
    _enteredFullscreen = true;
    DesktopWindow.toggleFullscreen();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final k = e.logicalKey;
    final isDown = e is KeyDownEvent;
    final press = isDown || e is KeyRepeatEvent;
    if (_quick) {
      return _quickKey.currentState?.handleKey(e) ?? KeyEventResult.handled;
    }
    // Channel buttons switch straight away.
    if (k == LogicalKeyboardKey.channelDown || k == LogicalKeyboardKey.channelUp) {
      if (isDown) _zap(k == LogicalKeyboardKey.channelDown ? -1 : 1);
      return KeyEventResult.handled;
    }
    // Up/Down: the first press shows the info bar; while it's up, they switch.
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      final step = k == LogicalKeyboardKey.arrowUp ? -1 : 1;
      if (isDown) _overlay ? _zap(step) : _showOverlay();
      return KeyEventResult.handled;
    }
    if (isOkKey(k)) {
      if (isDown) {
        _okDown = true;
        _okHold?.cancel();
        _okHold = Timer(const Duration(milliseconds: 500), () {
          if (!mounted || !_okDown) return;
          _okDown = false;
          _openQuick();
        });
      } else if (e is KeyUpEvent) {
        _okHold?.cancel();
        if (_okDown) {
          _overlay || _pb.needsTap ? _togglePause() : _showOverlay();
        }
        _okDown = false;
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.mediaRewind ||
        k == LogicalKeyboardKey.mediaFastForward) {
      final back = k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind;
      if (press) _skip(back ? -1 : 1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.mediaPlayPause) {
      if (isDown) _togglePause();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaPlay || k == LogicalKeyboardKey.mediaPause) {
      if (isDown && _pb.paused == (k == LogicalKeyboardKey.mediaPlay)) _togglePause();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.info) {
      if (isDown) _showOverlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.contextMenu || k == LogicalKeyboardKey.keyG) {
      if (isDown) _openQuick();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyL) {
      if (isDown) _lastChannel();
      return KeyEventResult.handled;
    }
    final typed = int.tryParse(e.character ?? '');
    if (typed != null && e.character!.length == 1) {
      if (isDown) _digit(typed);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyF || k == LogicalKeyboardKey.f11) {
      if (isDown) _toggleFullscreen();
      return KeyEventResult.handled;
    }
    // Desktop keyboards have no Back key; Android's Back is handled by the system.
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.backspace) {
      if (!isDown) return KeyEventResult.handled;
      if (k == LogicalKeyboardKey.escape && DesktopWindow.fullscreen.value) {
        DesktopWindow.setFullscreen(false);
      } else {
        _close();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final pb = AppScope.of(context).playback;
    return PopScope(
      // Back closes the quick guide first.
      canPop: !_quick,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _quick) _closeQuick();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          autofocus: true,
          onKeyEvent: _onKey,
          child: MouseRegion(
            // On computers, moving the mouse brings the info bar back.
            // Only a real mouse: phones report a tap as a brief hover too.
            // The pointer goes away with it. Browsers can report a "move" of
            // nothing when the pointer changes; that doesn't count.
            cursor: _overlay ? MouseCursor.defer : SystemMouseCursors.none,
            onHover: (e) {
              if (e.kind != PointerDeviceKind.mouse || e.delta == Offset.zero) return;
              _overlay ? _scheduleHide() : _showOverlay();
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleOverlay,
              // Double-click for full screen on computers; on phones it would
              // delay every tap, and the full-screen button does it instead.
              onDoubleTap:
                  DesktopWindow.canFullscreen && !isCompact(context) ? _toggleFullscreen : null,
              onVerticalDragStart: (d) {
                final h = MediaQuery.sizeOf(context).height;
                final edge = (h * 0.18).clamp(60.0, 140.0);
                _swipeFromEdge = d.globalPosition.dy < edge || d.globalPosition.dy > h - edge;
              },
              onVerticalDragEnd: (d) {
                final v = d.primaryVelocity ?? 0;
                if (!_swipeFromEdge && v.abs() > 300) _zap(v < 0 ? 1 : -1);
              },
              child: ListenableBuilder(
                listenable: pb,
                builder: (context, _) => Stack(fit: StackFit.expand, children: [
                  pb.view(),
                  if (pb.current == null && !pb.buffering && _pending == null)
                    const Center(
                      child: Text('Nothing is playing. Press Back to pick a channel.',
                          style: TextStyle(color: muted, fontSize: 18)),
                    ),
                  if ((pb.buffering || _pending != null) && pb.error == null)
                    const Center(child: CircularProgressIndicator(color: accent)),
                  if (pb.error != null && _pending == null) Center(child: _errorBox(pb.error!)),
                  if (pb.notice != null)
                    Positioned(
                      left: 48,
                      right: 48,
                      top: 32,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          decoration: BoxDecoration(
                              color: const Color(0xF00F131B),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: Ui.warn)),
                          child: Text(pb.notice!, style: const TextStyle(fontSize: 16)),
                        ),
                      ),
                    ),
                  if (pb.needsTap && pb.error == null)
                    const Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.play_circle_fill, size: 72, color: accent),
                        SizedBox(height: 8),
                        Text('Click or press OK to start', style: TextStyle(fontSize: 18)),
                      ]),
                    ),
                  IgnorePointer(
                    ignoring: !_overlay,
                    child: AnimatedOpacity(
                      opacity: _overlay ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Align(alignment: Alignment.bottomCenter, child: _infoBar()),
                    ),
                  ),
                  // Phone-width screens: channel up/down at the middle of the
                  // right edge, clear of the home gesture at the bottom.
                  if (isCompact(context) && (pointerUi || Device.isPhone))
                    Positioned(
                      right: 0,
                      top: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        ignoring: !_overlay,
                        child: AnimatedOpacity(
                          opacity: _overlay ? 1 : 0,
                          duration: const Duration(milliseconds: 200),
                          child: SafeArea(
                            left: false,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 12),
                              child: ExcludeFocus(
                                child:
                                    Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                                  IconButton.filledTonal(
                                    tooltip: 'Previous channel',
                                    iconSize: 28,
                                    padding: const EdgeInsets.all(12),
                                    onPressed: () => _zap(-1),
                                    icon: const Icon(Icons.keyboard_arrow_up),
                                  ),
                                  const SizedBox(height: 20),
                                  IconButton.filledTonal(
                                    tooltip: 'Next channel',
                                    iconSize: 28,
                                    padding: const EdgeInsets.all(12),
                                    onPressed: () => _zap(1),
                                    icon: const Icon(Icons.keyboard_arrow_down),
                                  ),
                                ]),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  // Back (and, on phones, picture-in-picture) at the top left.
                  // The TV's remote has its own Back button.
                  if (pointerUi || Device.isPhone)
                    Positioned(
                      left: 0,
                      top: 0,
                      child: IgnorePointer(
                        ignoring: !_overlay,
                        child: AnimatedOpacity(
                          opacity: _overlay ? 1 : 0,
                          duration: const Duration(milliseconds: 200),
                          child: SafeArea(
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: ExcludeFocus(
                                child: Row(mainAxisSize: MainAxisSize.min, children: [
                                  IconButton.filledTonal(
                                    tooltip: 'Back to the guide (Esc)',
                                    iconSize: 28,
                                    onPressed: () => _close(),
                                    icon: const Icon(Icons.arrow_back),
                                  ),
                                  if (isCompact(context)) ...[
                                    const SizedBox(width: 8),
                                    IconButton.filledTonal(
                                      tooltip: 'Quick guide',
                                      iconSize: 26,
                                      onPressed: _openQuick,
                                      icon: const Icon(Icons.view_list_rounded),
                                    ),
                                  ],
                                  if (Device.isPhone) ...[
                                    const SizedBox(width: 8),
                                    IconButton.filledTonal(
                                      tooltip: 'Picture-in-picture',
                                      iconSize: 26,
                                      onPressed: Device.enterPip,
                                      icon: const Icon(Icons.picture_in_picture_alt),
                                    ),
                                  ],
                                ]),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_quick)
                    QuickGuide(
                      key: _quickKey,
                      current: pb.list,
                      onClose: _closeQuick,
                      onPick: (ch, list) {
                        _closeQuick();
                        _tune(ch, list);
                      },
                    ),
                  if (_digits.isNotEmpty)
                    Positioned(
                      right: 48,
                      top: 40,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
                        decoration: BoxDecoration(
                            color: const Color(0xE60F131B),
                            borderRadius: BorderRadius.circular(Ui.rMd)),
                        child: Text(_digits, style: Ui.display),
                      ),
                    ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Pause, back, forward, how far behind live, and the way back to it.
  Widget _transport(Channel shown, {bool phone = false}) {
    final pb = _pb;
    // Not while flicking to another channel.
    if (pb.current == null || shown.id != pb.current!.id) return const SizedBox(height: 40);
    final max = pb.rewindable;
    final behind = _skipTo ?? pb.behind;
    final live = _skipTo == null ? pb.atLive : _skipTo! < LiveWindow.liveSlack;
    final touch = pointerUi || Device.isPhone;
    final window = Row(mainAxisSize: MainAxisSize.min, children: [
      HoverBuilder(
        onTap: live ? null : _goLive,
        builder: (hover) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
              color: live ? Ui.live : (hover ? const Color(0x40FFFFFF) : const Color(0x24FFFFFF)),
              borderRadius: BorderRadius.circular(6)),
          child: Text(live ? 'LIVE' : (touch ? 'GO LIVE' : 'BEHIND LIVE'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: .6)),
        ),
      ),
      if (!live) ...[
        const SizedBox(width: 10),
        Text('-${clockOf(behind)}',
            style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()])),
      ],
    ]);
    Widget button(IconData icon, String tip, VoidCallback onTap, {double size = 26}) =>
        IconButton(tooltip: tip, iconSize: size, onPressed: onTap, icon: Icon(icon));
    // The strip: everything the server still has, oldest on the left.
    final strip = max < const Duration(seconds: 20)
        ? const SizedBox()
        : LayoutBuilder(builder: (context, c) {
            final f = (1 - behind.inMilliseconds / max.inMilliseconds).clamp(0.0, 1.0);
            void at(double dx) {
              final x = (dx / c.maxWidth).clamp(0.0, 1.0);
              _seekTo(max * (1 - x));
            }

            return MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) => at(d.localPosition.dx),
                child: SizedBox(
                  height: 26,
                  child: Stack(alignment: Alignment.centerLeft, children: [
                    Container(
                        height: 5,
                        decoration: BoxDecoration(
                            color: const Color(0x33FFFFFF),
                            borderRadius: BorderRadius.circular(3))),
                    FractionallySizedBox(
                        widthFactor: f,
                        child: Container(
                            height: 5,
                            decoration: BoxDecoration(
                                color: live ? Ui.live : Ui.text,
                                borderRadius: BorderRadius.circular(3)))),
                    Align(
                      alignment: Alignment(f * 2 - 1, 0),
                      child: Container(
                          width: 13,
                          height: 13,
                          decoration:
                              const BoxDecoration(color: Colors.white, shape: BoxShape.circle)),
                    ),
                  ]),
                ),
              ),
            );
          });
    return Row(children: [
      if (touch) ...[
        button(pb.paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
            pb.paused ? 'Play (Space)' : 'Pause (Space)', _togglePause,
            size: 32),
        button(Icons.replay_10_rounded, 'Back 10 seconds (Left)', () => _skip(-1)),
        if (!live) button(Icons.forward_10_rounded, 'Forward 10 seconds (Right)', () => _skip(1)),
        const SizedBox(width: 6),
      ] else ...[
        Icon(pb.paused ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 28),
        const SizedBox(width: 12),
      ],
      window,
      const SizedBox(width: 16),
      Expanded(child: strip),
      if (max >= const Duration(seconds: 20)) ...[
        const SizedBox(width: 12),
        Text(clockOf(max), style: Ui.caption),
      ],
      if (touch && !phone) ...[
        const SizedBox(width: 6),
        if (_app.lastChannel != null)
          button(Icons.swap_horiz_rounded, 'Last channel (L)', _lastChannel),
        button(Icons.view_list_rounded, 'Quick guide (G)', _openQuick),
      ],
    ]);
  }

  void _goLive() {
    _pb.goLive();
    _showOverlay();
  }

  Widget _errorBox(String error) => Container(
        padding: const EdgeInsets.all(20),
        margin: const EdgeInsets.symmetric(horizontal: 80),
        decoration: BoxDecoration(
            color: const Color(0xEE0F131B),
            borderRadius: BorderRadius.circular(Ui.rLg),
            border: Border.all(color: Ui.lineStrong)),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.signal_wifi_bad, size: 40, color: Ui.live),
          const SizedBox(height: 8),
          const Text('This channel is not playing.',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(error, textAlign: TextAlign.center, style: const TextStyle(color: muted)),
        ]),
      );

  Widget _infoBar() {
    final ch = _shown;
    if (ch == null) return const SizedBox.shrink();
    final clock = DateTime.now();
    // Behind live, the programme is the one that was on then.
    final now = ch.id == _pb.current?.id && !_pb.atLive ? clock.subtract(_pb.behind) : clock;
    final guide = _programmesOf(ch);
    final current = guide.where((p) => p.isLiveAt(now)).firstOrNull;
    final next = guide.where((p) => p.start.isAfter(now)).firstOrNull;
    final compact = isCompact(context);
    if (compact) return _infoBarPhone(ch, current, now);
    return Container(
      width: double.infinity,
      padding: compact
          ? const EdgeInsets.fromLTRB(12, 24, 12, 12)
          : const EdgeInsets.fromLTRB(48, 40, 48, 32),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0xE6000000)],
        ),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        ChannelLogo(ch.logo, size: compact ? 44 : 80),
        SizedBox(width: compact ? 10 : 20),
        Expanded(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Text('${ch.number}',
                      style: TextStyle(
                          color: accent, fontSize: compact ? 16 : 22, fontWeight: FontWeight.w700)),
                  SizedBox(width: compact ? 8 : 12),
                  Expanded(
                    child: Text(ch.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: compact ? 17 : 24, fontWeight: FontWeight.w700)),
                  ),
                  if (!compact) Text(hm(clock), style: const TextStyle(fontSize: 20)),
                  // Mouse buttons; the remote uses keys, so keep them out of focus.
                  ExcludeFocus(
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const SizedBox(width: 12),
                      if (pointerUi) ...[
                        IconButton(
                          tooltip: 'Previous channel (Up)',
                          onPressed: () => _zap(-1),
                          icon: const Icon(Icons.keyboard_arrow_up),
                        ),
                        IconButton(
                          tooltip: 'Next channel (Down)',
                          onPressed: () => _zap(1),
                          icon: const Icon(Icons.keyboard_arrow_down),
                        ),
                      ],
                      if (DesktopWindow.canFullscreen)
                        ValueListenableBuilder<bool>(
                          valueListenable: DesktopWindow.fullscreen,
                          builder: (context, fs, _) => IconButton(
                            tooltip: 'Full screen (F)',
                            onPressed: _toggleFullscreen,
                            icon: Icon(fs ? Icons.fullscreen_exit : Icons.fullscreen),
                          ),
                        ),
                    ]),
                  ),
                ]),
                const SizedBox(height: 8),
                if (current != null) ...[
                  Text('${hm(current.start)} – ${hm(current.end)}   ${current.title}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 17)),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: current.progressAt(now),
                    minHeight: 5,
                    borderRadius: BorderRadius.circular(5),
                    color: accent,
                    backgroundColor: const Color(0x33FFFFFF),
                  ),
                ] else
                  const Text('No programme info', style: TextStyle(color: muted)),
                if (next != null) ...[
                  const SizedBox(height: 6),
                  Text('Next  ${hm(next.start)}   ${next.title}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: muted)),
                ],
                const SizedBox(height: 10),
                ExcludeFocus(child: _transport(ch)),
                if (!pointerUi) ...[
                  const SizedBox(height: 8),
                  Text(
                      '${_pb.paused ? 'OK play' : 'OK pause'}   ·   ◀ ▶ back / forward   ·   '
                      '▲ ▼ channel   ·   hold OK: quick guide',
                      style: Ui.caption),
                ],
              ]),
        ),
      ]),
    );
  }

  /// Phones: channel and show on top, time bar, then centred controls.
  Widget _infoBarPhone(Channel ch, Programme? current, DateTime now) {
    Widget button(IconData icon, String tip, VoidCallback onTap) => IconButton.filledTonal(
          tooltip: tip,
          iconSize: 28,
          padding: const EdgeInsets.all(12),
          onPressed: onTap,
          icon: Icon(icon),
        );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 40, 16, 20),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0xE6000000)],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                ChannelLogo(ch.logo, size: 36),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${ch.number}  ${ch.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    Text(current?.title ?? 'No programme info',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: muted)),
                  ]),
                ),
                const SizedBox(width: 10),
                Text(hm(now), style: const TextStyle(fontSize: 14)),
              ]),
              if (current != null) ...[
                const SizedBox(height: 10),
                Row(children: [
                  Text(hm(current.start), style: const TextStyle(fontSize: 12, color: muted)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: LinearProgressIndicator(
                      value: current.progressAt(now),
                      minHeight: 4,
                      borderRadius: BorderRadius.circular(2),
                      color: accent,
                      backgroundColor: const Color(0x33FFFFFF),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(hm(current.end), style: const TextStyle(fontSize: 12, color: muted)),
                ]),
              ],
              const SizedBox(height: 8),
              ExcludeFocus(child: _transport(ch, phone: true)),
              // Channel up/down sit at the right edge (see build), away from
              // the bottom where the phone's home gesture is.
              if (DesktopWindow.canFullscreen) ...[
                const SizedBox(height: 6),
                ExcludeFocus(
                  child: Center(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: DesktopWindow.fullscreen,
                      builder: (context, fs, _) => button(
                          fs ? Icons.fullscreen_exit : Icons.fullscreen,
                          'Full screen',
                          _toggleFullscreen),
                    ),
                  ),
                ),
              ],
            ]),
      ),
    );
  }
}
