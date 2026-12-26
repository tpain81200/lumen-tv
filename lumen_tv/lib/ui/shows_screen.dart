import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models.dart';
import '../my_tv.dart';
import '../vod/vod_data.dart';
import 'live_show.dart';
import 'programme_sheet.dart';
import 'shell.dart';
import 'tv_widgets.dart';
import 'vod_widgets.dart';

/// My Shows: a picture card for each show you follow, in rows: on now, coming
/// up, and not on soon. Reminders for anything else have a row of their own.
class ShowsScreen extends StatefulWidget {
  const ShowsScreen({super.key});

  @override
  State<ShowsScreen> createState() => _ShowsScreenState();
}

class _ShowsScreenState extends State<ShowsScreen> {
  final _first = FocusNode(debugLabel: 'shows-empty');

  /// One per card, so the selection stays with its card when cards move.
  final Map<String, FocusNode> _nodes = {};
  String? _firstId;
  bool _active = false;
  late final Timer _tick;

  /// Pictures from the on-demand titles of the same name.
  final Map<String, VodTitle?> _art = {};
  final Set<String> _artAsked = {};
  VodRepo? _artFrom;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && _active) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.of(context);
    if (active && !_active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !TickerMode.of(context)) return;
        final n = _nodes[_firstId] ?? _first;
        if (n.context != null) n.requestFocus();
      });
    }
    _active = active;
  }

  @override
  void dispose() {
    _tick.cancel();
    _first.dispose();
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  /// Looks up pictures, a few at a time.
  void _askArt(AppState app, Iterable<String> shows) {
    final vod = app.vod;
    if (!identical(vod, _artFrom)) {
      _artFrom = vod;
      _art.clear();
      _artAsked.clear();
    }
    if (vod == null) return;
    final want = [
      for (final s in shows)
        if (_artAsked.add(s)) s
    ];
    if (want.isEmpty) return;
    final left = want.iterator;
    Future<void> work() async {
      while (left.moveNext()) {
        final s = left.current;
        try {
          final t = await onDemand(vod, s);
          if (!mounted || !identical(vod, _artFrom)) return;
          if (t != null) setState(() => _art[s] = t);
        } catch (_) {
          _artAsked.remove(s); // try again another time
        }
      }
    }

    for (var i = 0; i < 3; i++) {
      unawaited(work());
    }
  }

  Future<void> _openReminder(AppState app, Reminder r) async {
    final ch = app.channelById(r.channelId);
    final p = ch == null
        ? null
        : (await app.guideFor(ch)).where((p) => p.start.isAtSameMomentAs(r.start)).firstOrNull;
    if (!mounted) return;
    // No longer in the guide: all that's left to do is take it away.
    ch == null || p == null ? app.removeReminder(r) : await showProgrammeSheet(context, ch, p);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final now = DateTime.now();
    if (app.shows.isEmpty && app.reminders.isEmpty) {
      _firstId = null;
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.bookmark_add_outlined, size: 52, color: Ui.faint),
          const SizedBox(height: 14),
          const Text('No shows yet', style: Ui.title),
          const SizedBox(height: 8),
          Text(
              'In the guide, ${pointerUi ? 'click a show coming up' : 'press OK on a show coming up'},\n'
              'then choose Follow show or Remind me.',
              textAlign: TextAlign.center,
              style: Ui.body),
          const SizedBox(height: 20),
          TvButton(
              label: 'Open the guide',
              icon: Icons.view_timeline_rounded,
              primary: true,
              focusNode: _first,
              onPressed: () => ShellScope.of(context)?.goPage(guidePage)),
        ]),
      );
    }
    final cards =
        showCards(app.shows, app.airings, now, nonStop: (s) => app.nonStop?.of(s) ?? const []);
    // Those already on a card above have a bell there.
    final shown = {
      for (final c in cards.next) Reminder(c.programme!.start, c.channel!.id, c.programme!.title).id
    };
    final reminders = [
      for (final r in app.reminders)
        if (!shown.contains(r.id)) r
    ];
    _askArt(app, [...app.shows, for (final r in reminders) showOf(r.title)]);

    final rows = <(String, String?, List<Widget>)>[
      (
        'On now',
        pointerUi ? null : 'Hold OK for all its channels and episodes',
        [for (final c in cards.now) _card(app, c, now)]
      ),
      ('Coming up', 'next 24 hours', [for (final c in cards.next.take(40)) _card(app, c, now)]),
      if (!app.showsLoading)
        ('Not on soon', null, [for (final c in cards.idle) _card(app, c, now)]),
      ('Reminders', null, [for (final r in reminders) _reminder(app, r, now)]),
    ].where((r) => r.$3.isNotEmpty).toList();
    final ids = {
      for (final r in rows)
        for (final w in r.$3) (w.key! as ValueKey<String>).value
    };
    _firstId = ids.firstOrNull;
    _nodes.removeWhere((id, n) {
      if (ids.contains(id)) return false;
      // Still attached until this frame is built.
      WidgetsBinding.instance.addPostFrameCallback((_) => n.dispose());
      return true;
    });
    return ListView(padding: const EdgeInsets.only(top: 6, bottom: 40), children: [
      for (final (label, hint, items) in rows)
        _CardRow(key: ValueKey(label), label: label, hint: hint, children: items),
      if (app.showsLoading)
        const Padding(
          padding: EdgeInsets.all(20),
          child: Row(children: [
            SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 12),
            Text('Checking the guide for your shows…', style: Ui.caption),
          ]),
        ),
    ]);
  }

  Widget _card(AppState app, ShowCard c, DateTime now) {
    final p = c.programme, ch = c.channel;
    final live = ch != null && (p == null || p.isLiveAt(now));
    void page() => openShow(context, c.show);
    return _ShowTile(
      key: ValueKey(c.id),
      node: _nodes[c.id] ??= FocusNode(debugLabel: 'show ${c.id}'),
      title: c.title,
      sub: ch == null
          ? 'Not in the next 24 hours'
          : p == null
              ? 'Plays 24/7'
              : live
                  ? '${ch.name}  ·  until ${hm(p.end)}'
                  : '${_when(p, now)}  ·  ${ch.name}',
      art: _art[c.show],
      channel: ch,
      live: live,
      progress: live ? p?.progressAt(now) : null,
      bell: p != null && app.hasReminder(ch!, p),
      onSelect: () => ch == null
          ? page()
          : live
              ? watchChannel(context, ch)
              : showProgrammeSheet(context, ch, p!),
      onLongSelect: page,
    );
  }

  Widget _reminder(AppState app, Reminder r, DateTime now) {
    final ch = app.channelById(r.channelId);
    final at = Programme(title: r.title, description: '', start: r.start, end: r.start);
    final id = 'reminder ${r.id}';
    return _ShowTile(
      key: ValueKey(id),
      node: _nodes[id] ??= FocusNode(debugLabel: id),
      title: r.title,
      sub: '${_when(at, now)}${ch == null ? '' : '  ·  ${ch.name}'}',
      art: _art[showOf(r.title)],
      channel: ch,
      bell: true,
      onSelect: () => _openReminder(app, r),
      onLongSelect: () => openShow(context, showOf(r.title)),
    );
  }

  static String _when(Programme p, DateTime now) => whenLabel(p, now).split(' – ').first;
}

/// A heading and a row of cards that scrolls sideways.
class _CardRow extends StatelessWidget {
  final String label;
  final String? hint;
  final List<Widget> children;
  const _CardRow({super.key, required this.label, this.hint, required this.children});

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (f) {
        if (f) settleRow(context);
      },
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(label, style: Ui.heading),
                  if (hint != null) ...[
                    const SizedBox(width: 12),
                    Flexible(
                        child: Text(hint!,
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: Ui.caption)),
                  ],
                ]),
          ),
          SizedBox(
            height: _ShowTile.widthFor(context) * 9 / 16 + 86,
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(dragDevices: {
                PointerDeviceKind.touch,
                PointerDeviceKind.mouse,
                PointerDeviceKind.trackpad
              }),
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                itemCount: children.length,
                separatorBuilder: (_, __) => const SizedBox(width: 18),
                itemBuilder: (_, i) => children[i],
                findChildIndexCallback: (k) {
                  final i = children.indexWhere((c) => c.key == k);
                  return i < 0 ? null : i * 2;
                },
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// A wide picture with the show's name and when it's on underneath.
class _ShowTile extends StatelessWidget {
  final FocusNode node;
  final String title;
  final String sub;
  final VodTitle? art;
  final Channel? channel;
  final bool live;
  final double? progress;
  final bool bell;
  final VoidCallback onSelect;
  final VoidCallback onLongSelect;

  const _ShowTile({
    super.key,
    required this.node,
    required this.title,
    required this.sub,
    required this.art,
    required this.channel,
    this.live = false,
    this.progress,
    this.bell = false,
    required this.onSelect,
    required this.onLongSelect,
  });

  static double widthFor(BuildContext context) => isCompact(context) ? 220 : 268;

  @override
  Widget build(BuildContext context) {
    final w = widthFor(context), h = w * 9 / 16;
    final picture = art?.backdrop ?? art?.poster;
    final logo = DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF1E3A40), Ui.raised]),
      ),
      child: Center(
        child: channel != null
            ? ChannelLogo(channel!.logo, size: 72)
            : const Icon(Icons.tv_rounded, size: 44, color: Ui.faint),
      ),
    );
    return SizedBox(
      width: w,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        LiftCard(
          width: w,
          height: h,
          lift: 1.05,
          focusNode: node,
          onSelect: onSelect,
          onLongSelect: onLongSelect,
          child: Stack(fit: StackFit.expand, children: [
            Artwork(picture,
                alignment: art?.backdrop != null ? Alignment.center : const Alignment(0, -0.6),
                cacheWidth: 560,
                fallback: logo),
            if (live)
              Positioned(
                left: 10,
                top: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(color: Ui.live, borderRadius: BorderRadius.circular(5)),
                  child: const Text('LIVE',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
                ),
              ),
            if (bell)
              Positioned(
                right: 8,
                top: 8,
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: const BoxDecoration(color: Color(0xB3080B11), shape: BoxShape.circle),
                  child: const Icon(Icons.notifications_active_rounded, size: 16, color: accent),
                ),
              ),
            if (progress != null)
              Positioned(left: 10, right: 10, bottom: 8, child: ProgressLine(progress!, height: 4)),
          ]),
        ),
        const SizedBox(height: 11),
        Text(title,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: Ui.label.copyWith(fontSize: 16)),
        const SizedBox(height: 2),
        Text(sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Ui.caption.copyWith(fontSize: 13, color: live ? accent : Ui.dim)),
      ]),
    );
  }
}
