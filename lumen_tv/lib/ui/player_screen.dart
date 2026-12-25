import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../desktop_window.dart';
import '../device.dart';
import '../models.dart';
import '../playback.dart';
import 'tv_widgets.dart';

/// Full-screen view of the shared player.
/// Up/Down or CH+/CH- zap through the current group; OK toggles the info bar;
/// Back returns to the guide and the channel keeps playing there.
/// C / CC key: subtitles on/off. Computers: F, F11 or double-click for full
/// screen; Escape leaves full screen first.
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
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _zapTimer?.cancel();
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
    setState(() => _overlay = true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _overlay = false);
    });
  }

  void _toggleOverlay() {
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
      if (isDown) _toggleOverlay();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.info) {
      if (isDown) _showOverlay();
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
    return Scaffold(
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
                              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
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
              ]),
            ),
          ),
        ),
      ),
    );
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
    final now = DateTime.now();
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
                  if (!compact) Text(hm(now), style: const TextStyle(fontSize: 20)),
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
              // Channel up/down sit at the right edge (see build), away from
              // the bottom where the phone's home gesture is.
              if (DesktopWindow.canFullscreen) ...[
                const SizedBox(height: 14),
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
