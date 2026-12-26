import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../models.dart';
import '../my_tv.dart';
import 'tv_widgets.dart';

/// Channels over the picture, without leaving what's on: Left/Right choose
/// the list (recent, favourites, topics, the group you're in), Up/Down a
/// channel, OK watches it, Back closes.
class QuickGuide extends StatefulWidget {
  /// The group the player is moving through.
  final List<Channel> current;
  final void Function(Channel, List<Channel>) onPick;
  final VoidCallback onClose;

  const QuickGuide({super.key, required this.current, required this.onPick, required this.onClose});

  @override
  State<QuickGuide> createState() => QuickGuideState();
}

class QuickGuideState extends State<QuickGuide> {
  static const _rowH = 74.0;
  final _scroll = ScrollController();
  late final List<(String, List<Channel>)> _tabs = _build();
  int _tab = 0;
  int _row = 0;
  bool _okDown = false; // the OK that opened this may still be held
  final Set<String> _asked = {};

  List<(String, List<Channel>)> _build() {
    final app = AppScope.read(context);
    final playing = app.playback.current;
    final favs = app.channelsFor(AppState.favId);
    final recent = app.recentChannels.where((c) => c.id != playing?.id).toList();
    // Name the player's list, if it's the channel's own group.
    final group = playing == null ? '' : app.categoryName(playing.categoryId);
    final own = playing != null && widget.current.every((c) => c.categoryId == playing.categoryId);
    return [
      if (recent.isNotEmpty) ('Recent', recent),
      if (favs.isNotEmpty) ('Favourites', favs),
      if (widget.current.isNotEmpty)
        (own && group.isNotEmpty ? group : 'This list', widget.current),
      for (final t in Topic.values)
        if (app.topics[t] case final l?) (t.name_, l),
      if (app.library != null) ('All', app.channelsFor(AppState.allId)),
    ];
  }

  List<Channel> get _list => _tabs.isEmpty ? const [] : _tabs[_tab].$2;

  @override
  void initState() {
    super.initState();
    _place();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Starts on the channel playing, if it's in this list.
  void _place() {
    final id = AppScope.read(context).playback.current?.id;
    final i = _list.indexWhere((c) => c.id == id);
    _row = i < 0 ? 0 : i;
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(center: true));
  }

  void _reveal({bool center = false}) {
    if (!mounted || !_scroll.hasClients) return;
    final pos = _scroll.position;
    final top = _row * _rowH, room = pos.viewportDimension;
    final to = center
        ? top - (room - _rowH) / 2
        : top < pos.pixels
            ? top
            : top + _rowH > pos.pixels + room
                ? top + _rowH - room
                : pos.pixels;
    _scroll.jumpTo(to.clamp(0.0, pos.maxScrollExtent));
  }

  void _setTab(int i) {
    if (i < 0 || i >= _tabs.length || i == _tab) return;
    setState(() => _tab = i);
    _place();
  }

  void _pick(int i) {
    if (i < _list.length) widget.onPick(_list[i], _list);
  }

  /// Keys, passed on by the player while this is open.
  KeyEventResult handleKey(KeyEvent e) {
    final k = e.logicalKey;
    final press = e is KeyDownEvent || e is KeyRepeatEvent;
    if (isOkKey(k)) {
      if (e is KeyDownEvent) _okDown = true;
      if (e is KeyUpEvent && _okDown) _pick(_row);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape ||
        k == LogicalKeyboardKey.backspace ||
        k == LogicalKeyboardKey.contextMenu ||
        k == LogicalKeyboardKey.keyG) {
      if (e is KeyDownEvent) widget.onClose();
      return KeyEventResult.handled;
    }
    int? step;
    if (k == LogicalKeyboardKey.arrowUp) step = -1;
    if (k == LogicalKeyboardKey.arrowDown) step = 1;
    if (k == LogicalKeyboardKey.channelUp || k == LogicalKeyboardKey.pageUp) step = -6;
    if (k == LogicalKeyboardKey.channelDown || k == LogicalKeyboardKey.pageDown) step = 6;
    if (step != null) {
      if (press && _list.isNotEmpty) {
        setState(() => _row = (_row + step!).clamp(0, _list.length - 1));
        _reveal();
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
      if (press) _setTab(_tab + (k == LogicalKeyboardKey.arrowLeft ? -1 : 1));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored; // Android's Back
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final now = DateTime.now();
    final w = MediaQuery.sizeOf(context).width;
    return Align(
      alignment: Alignment.centerLeft,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {}, // don't let clicks through to the video
        child: Container(
          width: w < 700 ? w : 540,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
                colors: [Color(0xF5080B11), Color(0xF0080B11), Color(0xC0080B11)],
                stops: [0, 0.85, 1]),
          ),
          child: SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(w < 700 ? 8 : 28, 20, 14, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  const SizedBox(width: 8),
                  const Expanded(child: Text('Quick guide', style: Ui.title)),
                  Text(hm(now), style: Ui.label),
                  if (pointerUi || w < 700)
                    PointerIconButton(Icons.close_rounded,
                        tooltip: 'Close (Esc)', onPressed: widget.onClose),
                  const SizedBox(width: 8),
                ]),
                const SizedBox(height: 12),
                _tabRow(),
                const SizedBox(height: 10),
                Expanded(
                  child: ListView.builder(
                    controller: _scroll,
                    itemExtent: _rowH,
                    itemCount: _list.length,
                    itemBuilder: (context, i) => _channel(app, _list[i], i, now),
                  ),
                ),
                if (!pointerUi && w >= 700)
                  const Padding(
                    padding: EdgeInsets.only(top: 10, left: 8),
                    child: Text('◀ ▶ lists   ·   OK watch   ·   Back close', style: Ui.caption),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tabRow() => SizedBox(
        height: 36,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (var i = 0; i < _tabs.length; i++)
            Builder(builder: (context) {
              if (i == _tab) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (context.mounted) {
                    Scrollable.ensureVisible(context, alignment: 0.4, duration: Ui.fast);
                  }
                });
              }
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GroupChip(label: _tabs[i].$1, selected: i == _tab, onTap: () => _setTab(i)),
              );
            }),
        ]),
      );

  Widget _channel(AppState app, Channel ch, int i, DateTime now) {
    if (ch.epgId != null && app.programmesFor(ch).isEmpty && _asked.add(ch.id)) {
      app.guideFor(ch).then((l) {
        if (mounted && l.isNotEmpty) setState(() {});
      });
    }
    final p = app.nowOn(ch, now);
    final next = app.programmesFor(ch).where((x) => x.start.isAfter(now)).firstOrNull;
    final sel = i == _row;
    final playing = app.playback.current?.id == ch.id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: HoverBuilder(
        onTap: () => _pick(i),
        builder: (hover) => AnimatedContainer(
          duration: Ui.fast,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: sel
                ? const Color(0x2E2EC4B6)
                : hover
                    ? const Color(0x14FFFFFF)
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(Ui.rMd),
            border: Border.all(color: sel ? Ui.accentBright : Colors.transparent, width: 1.5),
          ),
          child: Row(children: [
            ChannelLogo(ch.logo, size: 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p?.title ?? ch.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Ui.label.copyWith(fontSize: 16)),
                    const SizedBox(height: 2),
                    Text(
                        [
                          p == null ? '${ch.number}' : '${ch.number}  ${ch.name}',
                          if (next != null) '${hm(next.start)} ${next.title}',
                        ].join('   ·   '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Ui.caption),
                    if (p != null) ...[
                      const SizedBox(height: 5),
                      ProgressBar(p.progressAt(now)),
                    ],
                  ]),
            ),
            if (playing) ...[
              const SizedBox(width: 10),
              const Icon(Icons.volume_up_rounded, size: 18, color: Ui.accentBright),
            ],
          ]),
        ),
      ),
    );
  }
}

class ProgressBar extends StatelessWidget {
  final double value;
  const ProgressBar(this.value, {super.key});

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LinearProgressIndicator(
            value: value, minHeight: 3, color: accent, backgroundColor: const Color(0x24FFFFFF)),
      );
}
