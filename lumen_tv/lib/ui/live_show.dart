import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../my_tv.dart';
import '../vod/vod_data.dart';
import 'programme_sheet.dart';
import 'tv_widgets.dart';
import 'vod_browse_screen.dart' show openTitle;
import 'vod_widgets.dart';

/// Opens a show's page by name: its on-demand page (seasons and channels)
/// if there is one, otherwise a page with just the channels.
Future<void> openShow(BuildContext context, String title) async {
  final vod = AppScope.read(context).vod;
  VodTitle? hit;
  if (vod != null) {
    try {
      final (movies, series) = await vod.search(title).timeout(const Duration(seconds: 6));
      final k = showKey(title);
      hit = [...series, ...movies].where((t) => showKey(t.title) == k).firstOrNull;
    } catch (_) {}
  }
  if (!context.mounted) return;
  hit == null ? openLiveShow(context, title) : openTitle(context, hit);
}

void openLiveShow(BuildContext context, String title) =>
    context.push('/tv/${Uri.encodeComponent(packTitle(title))}');

/// The channels showing [title], now and in the next 24 hours, as a row of
/// cards. Takes no room when there are none.
class LiveAirings extends StatefulWidget {
  final String title;

  /// Films only: skips showings too short to be one.
  final bool movie;
  final FocusNode? firstNode;

  /// Told what was found (used by the page for shows that are only on live TV).
  final ValueChanged<List<Airing>>? onLoaded;

  const LiveAirings(
      {super.key, required this.title, this.movie = false, this.firstNode, this.onLoaded});

  @override
  State<LiveAirings> createState() => _LiveAiringsState();
}

class _LiveAiringsState extends State<LiveAirings> {
  List<Airing> _all = const [];
  bool _loaded = false;
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // After a page reload the channel list may still be on its way.
    if (!_loaded && AppScope.of(context).library != null) {
      _loaded = true;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    var l = await AppScope.read(context).airingsOf(widget.title);
    if (!mounted) return;
    if (widget.movie) {
      l = [
        for (final a in l)
          if (a.programme.end.difference(a.programme.start).inMinutes >= 65) a
      ];
    }
    setState(() => _all = l);
    widget.onLoaded?.call(l);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final now = DateTime.now();
    final l = [
      for (final a in _all)
        if (a.programme.end.isAfter(now)) a
    ];
    if (l.isEmpty) return const SizedBox();
    final live = l.where((a) => a.programme.isLiveAt(now)).length;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Text('On live TV', style: Ui.heading),
        const SizedBox(width: 10),
        Text(
            live == 0
                ? 'coming up in the next 24 hours'
                : 'on now on $live channel${live == 1 ? '' : 's'}',
            style: Ui.caption),
      ]),
      SizedBox(
        height: 134,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: const EdgeInsets.symmetric(vertical: 12),
          itemCount: l.length,
          separatorBuilder: (_, __) => const SizedBox(width: 14),
          itemBuilder: (context, i) {
            final a = l[i];
            final on = a.programme.isLiveAt(now);
            final bell = app.hasReminder(a.channel, a.programme);
            return LiftCard(
              width: 250,
              height: 110,
              lift: 1.04,
              focusNode: i == 0 ? widget.firstNode : null,
              onSelect: () => on
                  ? watchChannel(context, a.channel)
                  : showProgrammeSheet(context, a.channel, a.programme, showPage: false),
              child: Container(
                color: Ui.raised,
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    ChannelLogo(a.channel.logo, size: 34),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(a.channel.name,
                          maxLines: 2, overflow: TextOverflow.ellipsis, style: Ui.label),
                    ),
                    if (on)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration:
                            BoxDecoration(color: Ui.live, borderRadius: BorderRadius.circular(5)),
                        child: const Text('LIVE',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
                      )
                    else if (bell)
                      const Icon(Icons.notifications_active_rounded, size: 18, color: accent),
                  ]),
                  const Spacer(),
                  Text(whenLabel(a.programme, now),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Ui.caption.copyWith(color: on ? accent : Ui.dim)),
                  if (on) ...[
                    const SizedBox(height: 6),
                    ProgressLine(a.programme.progressAt(now), height: 3),
                  ],
                ]),
              ),
            );
          },
        ),
      ),
    ]);
  }
}

/// "Follow show" / "Following".
class FollowButton extends StatelessWidget {
  final String title;
  final FocusNode? focusNode;
  const FollowButton(this.title, {super.key, this.focusNode});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final on = app.follows(title);
    return TvButton(
        label: on ? 'Following' : 'Follow show',
        icon: on ? Icons.check_rounded : Icons.add_rounded,
        focusNode: focusNode,
        onPressed: () => app.toggleShow(title));
  }
}

/// A show that's on live TV but not on demand: about it, and where it's on.
class LiveShowScreen extends StatefulWidget {
  final String title;
  const LiveShowScreen({super.key, required this.title});

  @override
  State<LiveShowScreen> createState() => _LiveShowScreenState();
}

class _LiveShowScreenState extends State<LiveShowScreen> {
  final _first = FocusNode(debugLabel: 'live-show-first');
  final _follow = FocusNode(debugLabel: 'live-show-follow');
  List<Airing>? _found;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _follow.requestFocus();
    });
  }

  @override
  void dispose() {
    _first.dispose();
    _follow.dispose();
    super.dispose();
  }

  void _close() => context.canPop() ? context.pop() : context.go('/');

  @override
  Widget build(BuildContext context) {
    final compact = isCompact(context);
    final plot =
        _found?.map((a) => a.programme.description).where((d) => d.isNotEmpty).firstOrNull ?? '';
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.backspace): _close,
      },
      child: Scaffold(
        backgroundColor: Ui.bg,
        body: Stack(children: [
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                    center: Alignment(0.7, -0.6),
                    radius: 1,
                    colors: [Color(0x332EC4B6), Color(0x00080B11)]),
              ),
            ),
          ),
          ListView(
            padding: compact
                ? const EdgeInsets.fromLTRB(16, 72, 16, 24)
                : const EdgeInsets.fromLTRB(64, 110, 48, 48),
            children: [
              const Align(alignment: Alignment.centerLeft, child: Tag('ON LIVE TV')),
              const SizedBox(height: 14),
              Text(widget.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: Ui.display.copyWith(fontSize: compact ? 30 : 46)),
              if (plot.isNotEmpty) ...[
                const SizedBox(height: 14),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 700),
                  child: Text(plot, maxLines: 5, overflow: TextOverflow.ellipsis, style: Ui.body),
                ),
              ],
              const SizedBox(height: 24),
              Align(
                  alignment: Alignment.centerLeft,
                  child: FollowButton(widget.title, focusNode: _follow)),
              const SizedBox(height: 34),
              if (_found == null)
                const Align(alignment: Alignment.centerLeft, child: CircularProgressIndicator())
              else if (_found!.isEmpty)
                const Text('Not in the guide for the next 24 hours.', style: Ui.body),
              LiveAirings(
                title: widget.title,
                firstNode: _first,
                onLoaded: (l) {
                  setState(() => _found = l);
                  if (l.isEmpty || !_follow.hasFocus) return;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && _first.context != null) _first.requestFocus();
                  });
                },
              ),
            ],
          ),
          if (pointerUi || compact)
            Positioned(
              left: 8,
              top: 8,
              child: SafeArea(
                child: PointerIconButton(Icons.arrow_back_rounded,
                    tooltip: 'Back (Esc)', onPressed: _close),
              ),
            ),
        ]),
      ),
    );
  }
}
