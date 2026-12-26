import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../models.dart';
import '../playback.dart';
import 'guide_categories.dart';
import 'programme_sheet.dart';
import 'shell.dart';
import 'tv_widgets.dart';

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// The app's main screen: live preview top-left, programme details beside it,
/// and the guide grid below.
///
/// Up/Down: channel. Left/Right: previous/next programme.
/// OK: tune the preview to that channel; OK again on the playing channel: full
/// screen. On a later show, or holding OK: about the show, reminders, following.
/// Up from the first channel, or Left when there's nothing earlier: the row of
/// categories, which can be rearranged from its last button.
/// CH+/CH- or Page Up/Down: a screen of channels. Home/Info: back to now.
/// Back: what's playing, full screen. Hold Back: the tabs.
///
/// Mouse/touch: click a channel (or a show that's on now) to play it in the
/// preview; click it again or double-click for full screen. Click a later show
/// to read about it. Shift+scroll, a sideways trackpad scroll or swipe, or the
/// ◀ Now ▶ buttons move through time. Phones get a stacked layout and a
/// bottom navigation bar.
class GuideScreen extends StatefulWidget {
  const GuideScreen({super.key});

  @override
  State<GuideScreen> createState() => _GuideScreenState();
}

class _GuideScreenState extends State<GuideScreen> {
  static const _rowH = 60.0;

  // Set per build from the window size (see _layout).
  double _chanW = 300;
  Duration _span = const Duration(minutes: 150);
  bool _compact = false;

  String? _playingId; // channel the player is on; the grid only redraws when it changes
  double _hAccum = 0; // sideways scroll accumulated
  int? _lastTapRow;
  DateTime? _lastTapAt;

  /// Preview height as a share of the window height; width follows at 16:9.
  static const _previewShare = 1 / 3;

  int _row = 0;
  String? _category;
  DateTime _now = DateTime.now();
  late DateTime _cursor = _now;
  late DateTime _viewStart = _floor30(_now);
  final _scroll = ScrollController();
  final _gridFocus = FocusNode(debugLabel: 'guide-grid');
  final _selectedChip = FocusNode(debugLabel: 'guide-chip');
  final _lastChip = FocusNode(debugLabel: 'guide-chip-edit');
  bool _active = false; // this page is the one on screen
  final Set<String> _requested = {};
  late final Timer _tick;

  static DateTime _floor30(DateTime t) =>
      DateTime(t.year, t.month, t.day, t.hour, t.minute >= 30 ? 30 : 0);

  DateTime get _earliest => _floor30(_now);
  DateTime get _latest => _now.add(const Duration(hours: 34));

  AppState get _app => AppScope.read(context);
  Playback? _playback;
  List<Channel> get _channels => _app.visibleChannels;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _playback = _app.playback..addListener(_onPlayback);
      _onPlayback();
    });
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _playback?.removeListener(_onPlayback); // no context lookups while disposing
    _tick.cancel();
    _okHold?.cancel();
    _selectedChip.dispose();
    _lastChip.dispose();
    _scroll.dispose();
    _gridFocus.dispose();
    super.dispose();
  }

  /// When the group changes (or on first build), start on the playing channel.
  void _syncCategory(AppState app) {
    if (_category == app.selectedCategory) return;
    _category = app.selectedCategory;
    final list = app.visibleChannels;
    final playing = app.playback.current;
    final i = playing == null ? -1 : list.indexWhere((c) => c.id == playing.id);
    _row = i < 0 ? 0 : i;
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureRowVisible(center: true));
  }

  List<Programme> _progs(Channel c) {
    final l = _app.programmesFor(c);
    // No full-guide data: ask the provider for this channel once.
    if (l.isEmpty && _requested.add(c.id)) {
      _app.guideFor(c).then((g) {
        if (mounted && g.isNotEmpty) setState(() {});
      });
    }
    return l;
  }

  Programme? _at(List<Programme> l, DateTime t) {
    for (final p in l) {
      if (p.isLiveAt(t)) return p;
    }
    return null;
  }

  void _moveRow(int d) {
    final n = _channels.length;
    if (n == 0) return;
    final r = (_row + d).clamp(0, n - 1);
    if (r == _row) return;
    setState(() => _row = r);
    _ensureRowVisible();
  }

  /// False if there's nothing that way.
  bool _moveTime(int dir) {
    final list = _channels;
    if (list.isEmpty) return false;
    final l = _progs(list[_row]);
    final cur = _at(l, _cursor);
    // Nothing to browse before what's on now.
    if (dir < 0 &&
        ((cur != null && cur.isLiveAt(_now)) || (cur == null && !_cursor.isAfter(_now)))) {
      return false;
    }
    Programme? target;
    if (dir > 0) {
      final after = cur?.end ?? _cursor.add(const Duration(seconds: 1));
      for (final p in l) {
        if (!p.start.isBefore(after)) {
          target = p;
          break;
        }
      }
    } else {
      final before = cur?.start ?? _cursor;
      for (final p in l) {
        if (p.start.isBefore(before)) target = p;
      }
    }

    DateTime next = target?.start ??
        (dir > 0
            ? _floor30(_cursor).add(const Duration(minutes: 30))
            : _floor30(_cursor.subtract(const Duration(minutes: 1))));
    if (next.isBefore(_earliest)) next = _earliest;
    if (next.isAfter(_latest)) return false;
    // Can't go any further back.
    if (dir < 0 && !next.isBefore(_cursor) && target == null) return false;

    var view = _viewStart;
    final viewEnd = view.add(_span);
    if (next.isBefore(view)) {
      view = _floor30(next);
    } else if (!next.isBefore(viewEnd.subtract(const Duration(minutes: 30)))) {
      view = _floor30(next).subtract(const Duration(minutes: 30));
    }
    if (view.isBefore(_earliest)) view = _earliest;

    setState(() {
      _cursor = next;
      _viewStart = view;
    });
    return true;
  }

  void _ensureRowVisible({bool center = false}) {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final top = _row * _rowH;
    double? to;
    if (center) {
      to = top - (pos.viewportDimension - _rowH) / 2;
    } else if (top < pos.pixels) {
      to = top;
    } else if (top + _rowH > pos.pixels + pos.viewportDimension) {
      to = top + _rowH - pos.viewportDimension;
    }
    if (to != null) _scroll.jumpTo(to.clamp(0.0, pos.maxScrollExtent));
  }

  int get _pageRows => _scroll.hasClients
      ? math.max(1, (_scroll.position.viewportDimension / _rowH).floor() - 1)
      : 8;

  Timer? _okHold;
  bool _okDown = false;

  /// About the selected show. False if the guide has nothing there.
  bool _about() {
    final list = _channels;
    if (list.isEmpty) return false;
    final p = _at(_progs(list[_row]), _cursor);
    if (p == null) return false;
    showProgrammeSheet(context, list[_row], p, list: list);
    return true;
  }

  /// OK on a row: tune the preview; OK on the channel already playing: full
  /// screen. On a later show: about it.
  void _activate() {
    final list = _channels;
    if (list.isEmpty) return;
    final ch = list[_row];
    final p = _at(_progs(ch), _cursor);
    if (p != null && p.start.isAfter(DateTime.now()) && _about()) return;
    if (_app.playback.current?.id == ch.id) {
      _fullscreen();
    } else {
      _app.tune(ch, list);
    }
  }

  Future<void> _fullscreen({bool force = false}) async {
    if (!force && _app.playback.current == null) return;
    await context.push('/watch');
    // Zapping in full screen may have changed channel; follow it.
    if (!mounted) return;
    final playing = _app.playback.current;
    final i = playing == null ? -1 : _channels.indexWhere((c) => c.id == playing.id);
    if (i >= 0) setState(() => _row = i);
    _gridFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureRowVisible(center: true));
  }

  // ------------------------------------------------------------ mouse/touch

  void _layout(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    _compact = w < 700;
    _chanW = _compact ? 84 : (pointerUi && w < 1200 ? 240 : 300);
    _span = Duration(minutes: _compact ? 90 : (w < 1200 ? 120 : 150));
  }

  bool _isDoubleTap(int row) {
    final t = DateTime.now();
    final dbl = _lastTapRow == row &&
        _lastTapAt != null &&
        t.difference(_lastTapAt!) < const Duration(milliseconds: 400);
    _lastTapRow = row;
    _lastTapAt = t;
    return dbl;
  }

  /// Click on a channel: play it; again (or double-click): full screen.
  void _tapChannel(int i) {
    final list = _channels;
    if (i >= list.length) return;
    final ch = list[i];
    final dbl = _isDoubleTap(i);
    final wasSelected = _row == i;
    _gridFocus.requestFocus();
    setState(() {
      _row = i;
      _cursor = _now;
      if (_viewStart.isAfter(_now)) _viewStart = _floor30(_now);
    });
    final playing = _app.playback.current?.id == ch.id;
    _app.tune(ch, list);
    if (dbl || (playing && wasSelected)) _fullscreen(force: true);
  }

  /// Click on a show: one that's on now plays; a later one shows its details.
  void _tapProgramme(int i, Programme p) {
    final list = _channels;
    if (i >= list.length) return;
    final ch = list[i];
    final dbl = _isDoubleTap(i);
    final wasSelected = _row == i && identical(_at(_progs(ch), _cursor), p);
    final live = p.isLiveAt(_now);
    _gridFocus.requestFocus();
    setState(() {
      _row = i;
      _cursor = live ? _now : p.start;
    });
    if (!live) return;
    final playing = _app.playback.current?.id == ch.id;
    _app.tune(ch, list);
    if (dbl || (playing && wasSelected)) _fullscreen(force: true);
  }

  /// Moves the visible time window by one step (30 min on phones, 60 otherwise).
  void _shiftView(int dir) {
    var v = _viewStart.add(Duration(minutes: (_compact ? 30 : 60) * dir));
    if (v.isBefore(_earliest)) v = _earliest;
    final maxStart = _floor30(_latest.subtract(_span));
    if (v.isAfter(maxStart)) v = maxStart;
    if (v == _viewStart) return;
    setState(() {
      _viewStart = v;
      if (_cursor.isBefore(v) || !_cursor.isBefore(v.add(_span))) {
        _cursor = v.isAfter(_now) ? v : _now;
      }
    });
  }

  void _onPointerSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    var dx = e.scrollDelta.dx;
    if (dx == 0 && HardwareKeyboard.instance.isShiftPressed) dx = e.scrollDelta.dy;
    if (dx == 0) return;
    _hAccum += dx;
    if (_hAccum.abs() >= 100) {
      _shiftView(_hAccum > 0 ? 1 : -1);
      _hAccum = 0;
    }
  }

  void _onPlayback() {
    final id = _app.playback.current?.id;
    if (id != _playingId && mounted) setState(() => _playingId = id);
  }

  void _backToNow() {
    setState(() {
      _cursor = _now;
      _viewStart = _floor30(_now);
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final k = e.logicalKey;
    final active = e is KeyDownEvent || e is KeyRepeatEvent;
    void run(VoidCallback f) {
      if (active) f();
    }

    // Up from the first channel: on to the buttons above, then the tabs.
    if (k == LogicalKeyboardKey.arrowUp && _row == 0) {
      if (e is KeyDownEvent && _selectedChip.context != null) {
        _selectedChip.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      run(() => _moveRow(-1));
    } else if (k == LogicalKeyboardKey.arrowDown) {
      run(() => _moveRow(1));
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      // Left again at the start: up to the categories (not while held down).
      if (active && !_moveTime(-1) && e is KeyDownEvent && _selectedChip.context != null) {
        _selectedChip.requestFocus();
      }
    } else if (k == LogicalKeyboardKey.arrowRight) {
      run(() => _moveTime(1));
    } else if (k == LogicalKeyboardKey.channelUp || k == LogicalKeyboardKey.pageUp) {
      run(() => _moveRow(-_pageRows));
    } else if (k == LogicalKeyboardKey.channelDown || k == LogicalKeyboardKey.pageDown) {
      run(() => _moveRow(_pageRows));
    } else if (k == LogicalKeyboardKey.home || k == LogicalKeyboardKey.info) {
      run(_backToNow);
    } else if (isOkKey(k)) {
      // Act on key-up so the next screen doesn't receive the release.
      // Held: about the show.
      if (e is KeyDownEvent) {
        _okDown = true;
        _okHold?.cancel();
        _okHold = Timer(const Duration(milliseconds: 550), () {
          if (mounted && _okDown && _about()) _okDown = false;
        });
      } else if (e is KeyUpEvent) {
        _okHold?.cancel();
        if (_okDown) _activate();
        _okDown = false;
      }
    } else if (k == LogicalKeyboardKey.contextMenu) {
      if (e is KeyDownEvent) _openMenu();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _openMenu() => ShellScope.of(context)?.openMenu();

  /// When the shell switches to this page, give the guide keyboard focus.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.of(context);
    if (active && !_active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && TickerMode.of(context)) _gridFocus.requestFocus();
      });
    }
    _active = active;
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final lib = app.library;
    _layout(context);
    final screen = MediaQuery.sizeOf(context);
    final pad = screenPadding(context);

    Widget body;
    if (lib == null) {
      body = Center(
        child: app.loading
            ? const CircularProgressIndicator()
            : Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.error_outline, size: 48, color: Ui.live),
                const SizedBox(height: 12),
                Text(app.error ?? 'Nothing loaded.',
                    textAlign: TextAlign.center, style: const TextStyle(fontSize: 18)),
                const SizedBox(height: 20),
                TvButton(
                    label: 'Retry',
                    icon: Icons.refresh,
                    autofocus: true,
                    primary: true,
                    onPressed: app.reload),
              ]),
      );
    } else {
      _syncCategory(app);
      final list = app.visibleChannels;
      if (_row >= list.length) _row = math.max(0, list.length - 1);
      final ch = list.isEmpty ? null : list[_row];
      if (_compact) {
        final w = screen.width - pad.horizontal;
        final ph = math.min(w * 9 / 16, screen.height * 0.30);
        body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ListenableBuilder(
            listenable: app.playback,
            builder: (context, _) =>
                Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _preview(app.playback, w, ph),
              const SizedBox(height: 8),
              if (ch != null) _detailsCompact(app, ch),
            ]),
          ),
          const SizedBox(height: 6),
          _chips(app),
          const SizedBox(height: 6),
          Expanded(child: _gridArea(app, list)),
        ]);
      } else {
        // A third of the window height at 16:9, but never so wide that the
        // programme details beside it lose more than ~40% of the row.
        final contentW = screen.width - pad.horizontal; // the tabs are above, not beside
        final previewH =
            math.max(90.0, math.min(screen.height * _previewShare, contentW * 0.6 * 9 / 16));
        body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ListenableBuilder(
            listenable: app.playback,
            builder: (context, _) => SizedBox(
              height: previewH,
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _preview(app.playback, previewH * 16 / 9, previewH),
                const SizedBox(width: 24),
                Expanded(
                  child: ch == null
                      ? const SizedBox.shrink()
                      // Short windows (phones in landscape): the compact details fit.
                      : previewH < 200
                          ? _detailsCompact(app, ch)
                          : _details(app, ch),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          _chips(app),
          const SizedBox(height: 10),
          Expanded(child: _gridArea(app, list)),
        ]);
      }
    }

    return body;
  }

  /// The viewer's categories, and the chosen group if it isn't one of them.
  Widget _chips(AppState app) {
    final sel = app.selectedCategory;
    final ids = <String, String>{
      for (final id in app.guideCategories)
        if (app.channelsFor(id).isNotEmpty || id == AppState.allId) id: guideCategoryName(app, id),
      if (app.channelsFor(sel).isNotEmpty) sel: guideCategoryName(app, sel),
    };
    final shown = ids.containsKey(sel) ? sel : AppState.allId;
    Widget chip(String label, bool on, VoidCallback onTap, {IconData? icon, FocusNode? node}) =>
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: _FocusChip(label: label, icon: icon, selected: on, node: node, onSelect: onTap),
        );
    return SizedBox(
      height: 36,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, e) {
          // The row's ends are ends, whatever else is on the screen.
          if (e is! KeyUpEvent) {
            final at = FocusManager.instance.primaryFocus;
            if (e.logicalKey == LogicalKeyboardKey.arrowRight && at == _lastChip ||
                e.logicalKey == LogicalKeyboardKey.arrowLeft &&
                    at == _selectedChip &&
                    shown == ids.keys.first) {
              return KeyEventResult.handled;
            }
          }
          if (e.logicalKey != LogicalKeyboardKey.arrowDown) return KeyEventResult.ignored;
          if (e is KeyDownEvent) _gridFocus.requestFocus();
          return KeyEventResult.handled;
        },
        // Not a lazy list: the chosen one must be there to go to.
        child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final e in ids.entries)
                chip(e.value, e.key == shown, () {
                  app.selectCategory(e.key);
                  _gridFocus.requestFocus();
                }, node: e.key == shown ? _selectedChip : null),
              chip('All groups', false, () => ShellScope.of(context)?.pickGroup(),
                  icon: Icons.filter_list_rounded),
              chip('Edit', false, () => showGuideCategories(context),
                  icon: Icons.tune_rounded, node: _lastChip),
            ])),
      ),
    );
  }

  Widget _gridArea(AppState app, List<Channel> list) {
    return Focus(
      focusNode: _gridFocus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: list.isEmpty
          ? const Center(child: Text('No channels to show.', style: TextStyle(color: muted)))
          : Listener(
              onPointerSignal: _onPointerSignal,
              child: GestureDetector(
                // Sideways swipe on touch screens moves through time.
                onHorizontalDragEnd: (d) {
                  final v = d.primaryVelocity ?? 0;
                  if (v.abs() > 200) _shiftView(v < 0 ? 1 : -1);
                },
                child: LayoutBuilder(builder: (context, c) {
                  final gridW = c.maxWidth - _chanW;
                  final ppm = gridW / _span.inMinutes;
                  return Column(children: [
                    _timeline(gridW, ppm),
                    const SizedBox(height: 6),
                    Expanded(child: _grid(list, gridW, ppm, _playingId)),
                  ]);
                }),
              ),
            ),
    );
  }

  Widget _preview(Playback pb, double width, double height) {
    final ch = pb.current;
    return RepaintBoundary(
        child: MouseRegion(
      cursor: _compact ? MouseCursor.defer : SystemMouseCursors.click,
      child: GestureDetector(
        // Phones: only the full-screen button opens it (a tap on the video does nothing).
        onTap: _compact ? null : _fullscreen,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: width,
            height: height,
            color: Colors.black,
            child: Stack(fit: StackFit.expand, children: [
              if (ch != null) pb.view(),
              if (ch == null && !pb.buffering && pb.notice == null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                        pointerUi
                            ? 'Tap or click a channel to watch it here.'
                            : 'Pick a channel and press OK to watch it here.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: muted)),
                  ),
                ),
              if (pb.buffering && pb.error == null)
                const Center(
                    child: SizedBox(
                        width: 28,
                        height: 28,
                        child: CircularProgressIndicator(strokeWidth: 3, color: accent))),
              if (pb.error != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.signal_wifi_bad, size: 32, color: Ui.live),
                      const SizedBox(height: 6),
                      Text(pb.error!,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 12)),
                    ]),
                  ),
                ),
              if (pb.needsTap && pb.error == null)
                const Center(child: Icon(Icons.play_circle_fill, size: 48, color: accent)),
              if (pb.notice != null)
                Positioned(
                  left: 8,
                  right: 8,
                  top: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                        color: const Color(0xF00F131B),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Ui.warn)),
                    child: Text(pb.notice!,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12)),
                  ),
                ),
              if (ch != null)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(10, 14, 10, 6),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0xCC000000)],
                      ),
                    ),
                    child: Row(children: [
                      Expanded(
                        child: Text('${ch.number}  ${ch.name}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      ),
                      if (_compact)
                        PointerIconButton(Icons.fullscreen,
                            tooltip: 'Full screen', size: 26, onPressed: _fullscreen)
                      else if (pointerUi)
                        const Icon(Icons.fullscreen, size: 18, color: muted),
                    ]),
                  ),
                ),
            ]),
          ),
        ),
      ),
    ));
  }

  /// Watch / full screen and favourite buttons for mouse and touch.
  Widget _actions(AppState app, Channel ch, bool playing) {
    final fav = app.favorites.contains(ch.id);
    final p = _at(_progs(ch), _cursor);
    return Wrap(spacing: 10, runSpacing: 8, children: [
      TvButton(
        label: playing ? 'Full screen' : 'Watch',
        icon: playing ? Icons.fullscreen : Icons.play_arrow,
        primary: true,
        onPressed: () => playing ? _fullscreen() : _app.tune(ch, _channels),
      ),
      TvButton(
        label: fav ? 'Favourite' : 'Add to favourites',
        icon: fav ? Icons.star : Icons.star_border,
        onPressed: () => app.toggleFavorite(ch),
      ),
      if (p != null)
        TvButton(label: 'About this show', icon: Icons.info_outline_rounded, onPressed: _about),
    ]);
  }

  Widget _details(AppState app, Channel ch) {
    final p = _at(_progs(ch), _cursor);
    final live = p != null && p.isLiveAt(_now);
    final playing = app.playback.current?.id == ch.id;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        ChannelLogo(ch.logo, size: 40),
        const SizedBox(width: 12),
        Expanded(
          child: Text('${ch.number}  ${ch.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: muted, fontSize: 16)),
        ),
        if (app.loading || app.guideLoading) ...[
          const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 8),
          Text(app.loading ? 'Loading channels…' : 'Loading guide…',
              style: const TextStyle(color: muted)),
          const SizedBox(width: 20),
        ],
      ]),
      const SizedBox(height: 8),
      Text(p?.title.isNotEmpty == true ? p!.title : ch.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
      if (p != null) ...[
        const SizedBox(height: 4),
        Row(children: [
          if (live) _liveBadge(),
          Text(
            '${_dayLabel(p.start)}  ${hm(p.start)} – ${hm(p.end)}  ·  '
            '${p.end.difference(p.start).inMinutes} min',
            style: const TextStyle(color: accent, fontSize: 15),
          ),
        ]),
        const SizedBox(height: 6),
        Expanded(
          child: Text(p.description,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFC9D1D9), height: 1.3)),
        ),
      ] else ...[
        if (app.guideError != null)
          Text('Guide could not be loaded: ${app.guideError}',
              style: const TextStyle(color: Ui.live)),
        const Spacer(),
      ],
      if (pointerUi) ...[
        _actions(app, ch, playing),
        const SizedBox(height: 6),
        const Text(
            'Click a show on now to watch  ·  double-click for full screen  ·  '
            'Shift+scroll to move in time',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: muted, fontSize: 12)),
      ] else
        Text(
            '${p != null && !live ? 'OK: remind me, follow' : playing ? 'OK: full screen  ·  hold OK: about this show' : 'OK: watch in preview  ·  hold OK: about this show'}'
            '   ·   hold Back: tabs',
            style: const TextStyle(color: muted, fontSize: 13)),
    ]);
  }

  /// Phone layout: the selected channel and show in a few lines.
  Widget _detailsCompact(AppState app, Channel ch) {
    final p = _at(_progs(ch), _cursor);
    final live = p != null && p.isLiveAt(_now);
    final playing = app.playback.current?.id == ch.id;
    final fav = app.favorites.contains(ch.id);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        ChannelLogo(ch.logo, size: 24),
        const SizedBox(width: 8),
        Expanded(
          child: Text('${ch.number}  ${ch.name}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: muted, fontSize: 13)),
        ),
        if (app.guideLoading)
          const Padding(
            padding: EdgeInsets.only(right: 8),
            child:
                SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2)),
          ),
        Text(hm(_now), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ]),
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p?.title.isNotEmpty == true ? p!.title : ch.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            if (p != null)
              Row(children: [
                if (live) _liveBadge(small: true),
                Flexible(
                  child: Text('${_dayLabel(p.start)}  ${hm(p.start)} – ${hm(p.end)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: accent, fontSize: 13)),
                ),
              ]),
          ]),
        ),
        PointerIconButton(fav ? Icons.star : Icons.star_border,
            tooltip: fav ? 'Remove from favourites' : 'Add to favourites',
            color: fav ? Colors.amber : null,
            onPressed: () => app.toggleFavorite(ch)),
        PointerIconButton(playing ? Icons.fullscreen : Icons.play_arrow,
            tooltip: playing ? 'Full screen' : 'Watch',
            color: accent,
            size: 28,
            onPressed: () => playing ? _fullscreen() : _app.tune(ch, _channels)),
      ]),
    ]);
  }

  Widget _liveBadge({bool small = false}) => Container(
        margin: EdgeInsets.only(right: small ? 6 : 10),
        padding: EdgeInsets.symmetric(horizontal: small ? 4 : 6, vertical: 1),
        decoration: BoxDecoration(color: Ui.live, borderRadius: BorderRadius.circular(5)),
        child:
            Text('LIVE', style: TextStyle(fontSize: small ? 10 : 12, fontWeight: FontWeight.w800)),
      );

  String _dayLabel(DateTime t) {
    final today = DateTime(_now.year, _now.month, _now.day);
    final d = DateTime(t.year, t.month, t.day);
    final diff = d.difference(today).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Tomorrow';
    if (diff == -1) return 'Yesterday';
    return '${_weekdays[t.weekday - 1]} ${t.day}/${t.month}';
  }

  Widget _tinyButton(IconData icon, String tooltip, VoidCallback onTap) => Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(width: 28, height: 26, child: Icon(icon, size: 18, color: muted)),
        ),
      );

  Widget _timeline(double gridW, double ppm) {
    final slots = _span.inMinutes ~/ 30;
    final buttons = [
      _tinyButton(Icons.chevron_left, 'Earlier', () => _shiftView(-1)),
      _tinyButton(Icons.schedule, 'Now', _backToNow),
      _tinyButton(Icons.chevron_right, 'Later', () => _shiftView(1)),
    ];
    return SizedBox(
      height: 26,
      child: Row(children: [
        SizedBox(
          width: _chanW,
          child: _compact
              ? Row(children: buttons)
              : Row(children: [
                  Expanded(
                    child: Text(_dayLabel(_viewStart),
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                  ),
                  if (pointerUi) ...[...buttons, const SizedBox(width: 6)],
                ]),
        ),
        SizedBox(
          width: gridW,
          child: Stack(clipBehavior: Clip.hardEdge, children: [
            for (var k = 0; k < slots; k++)
              Positioned(
                left: k * 30 * ppm,
                top: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.only(left: 6),
                  decoration: const BoxDecoration(
                      border: Border(left: BorderSide(color: Color(0x33FFFFFF)))),
                  alignment: Alignment.centerLeft,
                  child: Text(hm(_viewStart.add(Duration(minutes: 30 * k))),
                      style: TextStyle(color: muted, fontSize: _compact ? 13 : 15)),
                ),
              ),
          ]),
        ),
      ]),
    );
  }

  Widget _grid(List<Channel> list, double gridW, double ppm, String? playingId) {
    final viewEnd = _viewStart.add(_span);
    final nowVisible = !_now.isBefore(_viewStart) && _now.isBefore(viewEnd);
    final nowX = _chanW + _now.difference(_viewStart).inSeconds / 60 * ppm;
    return Stack(children: [
      ListView.builder(
        controller: _scroll,
        itemExtent: _rowH,
        itemCount: list.length,
        itemBuilder: (context, i) =>
            _rowWidget(list[i], i, gridW, ppm, viewEnd, playingId == list[i].id),
      ),
      if (nowVisible)
        Positioned(
          left: nowX - 1,
          top: 0,
          bottom: 0,
          width: 2,
          child: const IgnorePointer(child: ColoredBox(color: Ui.live)),
        ),
    ]);
  }

  Widget _rowWidget(Channel ch, int i, double gridW, double ppm, DateTime viewEnd, bool isPlaying) {
    final selRow = i == _row;
    final l = _progs(ch);
    final cur = selRow ? _at(l, _cursor) : null;

    double x(DateTime t) => t.difference(_viewStart).inSeconds / 60 * ppm;

    final blocks = <Widget>[];
    if (l.isEmpty) {
      blocks.add(_block(i, 0, gridW, ch.name, null, focused: selRow, live: false));
    } else {
      for (final p in l) {
        if (!p.end.isAfter(_viewStart) || !p.start.isBefore(viewEnd)) continue;
        final left = math.max(0.0, x(p.start));
        final right = math.min(gridW, x(p.end));
        if (right - left < 2) continue;
        blocks.add(_block(i, left, right - left, p.title, p,
            focused: identical(p, cur), live: p.isLiveAt(_now)));
      }
    }

    final channelCell = HoverBuilder(
      onTap: () => _tapChannel(i),
      builder: (chanHover) => Container(
        width: _chanW,
        height: _rowH,
        margin: const EdgeInsets.only(bottom: 3, right: 3),
        padding: EdgeInsets.symmetric(horizontal: _compact ? 4 : 10),
        decoration: BoxDecoration(
          color: selRow
              ? Ui.raised
              : chanHover
                  ? const Color(0xFF1A202B)
                  : Ui.panel,
          borderRadius: BorderRadius.circular(Ui.rSm + 2),
          border: Border(
            left: BorderSide(color: selRow ? Ui.accent : Colors.transparent, width: 3),
          ),
        ),
        child: _compact
            ? Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                ChannelLogo(ch.logo, size: 28),
                const SizedBox(height: 2),
                isPlaying
                    ? const Icon(Icons.volume_up, size: 13, color: accent)
                    : Text('${ch.number}',
                        maxLines: 1,
                        style: TextStyle(
                            color: selRow ? Colors.white : muted, fontSize: 11, height: 1.1)),
              ])
            : Row(children: [
                SizedBox(
                  width: 44,
                  child: isPlaying
                      ? const Icon(Icons.volume_up, size: 18, color: accent)
                      : Text('${ch.number}', style: const TextStyle(color: muted, fontSize: 14)),
                ),
                ChannelLogo(ch.logo, size: 34),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(ch.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 15,
                          color: isPlaying ? accent : null,
                          fontWeight: selRow || isPlaying ? FontWeight.w700 : FontWeight.w400)),
                ),
              ]),
      ),
    );

    return Row(children: [
      channelCell,
      SizedBox(
        width: gridW - 3,
        height: _rowH,
        child: ClipRect(child: Stack(children: blocks)),
      ),
    ]);
  }

  /// A reminder is set for it, or the show is followed.
  bool _marked(int row, Programme p) {
    final list = _channels;
    return row < list.length && _app.hasReminder(list[row], p) || _app.follows(p.title);
  }

  Widget _block(int row, double left, double width, String title, Programme? p,
      {required bool focused, required bool live}) {
    return Positioned(
      left: left,
      width: width,
      top: 0,
      bottom: 3,
      child: HoverBuilder(
        onTap: () => p == null ? _tapChannel(row) : _tapProgramme(row, p),
        builder: (hovered) => Container(
          margin: const EdgeInsets.only(right: 3),
          padding: EdgeInsets.symmetric(horizontal: _compact ? 6 : 10),
          decoration: BoxDecoration(
            color: focused
                ? Ui.text
                : hovered
                    ? const Color(0xFF242B3A)
                    : live
                        ? Ui.raised
                        : Ui.surface,
            borderRadius: BorderRadius.circular(Ui.rSm + 2),
            boxShadow:
                focused ? const [BoxShadow(color: Color(0x40FFFFFF), blurRadius: 16)] : const [],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title.isEmpty ? 'Untitled' : title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: _compact ? 13 : 15,
                      fontWeight: focused ? FontWeight.w700 : FontWeight.w500,
                      color: focused ? Ui.bg : (live ? Ui.text : const Color(0xFFD5DAE3)))),
              if (p != null && width > 110)
                Text('${_marked(row, p) ? '● ' : ''}${hm(p.start)} – ${hm(p.end)}',
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    style: TextStyle(
                        color: focused ? const Color(0xFF4B5363) : Ui.faint, fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }
}

/// A group chip the remote can stop on.
class _FocusChip extends StatefulWidget {
  final String label;
  final IconData? icon;
  final bool selected;
  final FocusNode? node;
  final VoidCallback onSelect;
  const _FocusChip(
      {required this.label, this.icon, required this.selected, this.node, required this.onSelect});

  @override
  State<_FocusChip> createState() => _FocusChipState();
}

class _FocusChipState extends State<_FocusChip> {
  bool _focused = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) => Focus(
        focusNode: widget.node,
        onFocusChange: (f) {
          setState(() => _focused = f);
          if (f) Scrollable.ensureVisible(context, alignment: 0.5, duration: Ui.fast);
        },
        onKeyEvent: (_, e) {
          if (!isOkKey(e.logicalKey)) return KeyEventResult.ignored;
          if (e is KeyDownEvent) _down = true;
          if (e is KeyUpEvent) {
            if (_down) widget.onSelect();
            _down = false;
          }
          return KeyEventResult.handled;
        },
        child: HoverBuilder(
          onTap: widget.onSelect,
          builder: (hover) => GroupChip.chipBody(widget.label, widget.icon,
              selected: widget.selected, lit: hover, focused: _focused),
        ),
      );
}
