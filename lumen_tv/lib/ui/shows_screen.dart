import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models.dart';
import '../my_tv.dart';
import 'live_show.dart';
import 'programme_sheet.dart';
import 'shell.dart';
import 'tv_widgets.dart';

/// My Shows: when the shows you follow are on, the reminders you've set, and
/// the list of shows itself.
class ShowsScreen extends StatefulWidget {
  const ShowsScreen({super.key});

  @override
  State<ShowsScreen> createState() => _ShowsScreenState();
}

class _ShowsScreenState extends State<ShowsScreen> {
  final _first = FocusNode(debugLabel: 'shows-first');
  bool _active = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.of(context);
    if (active && !_active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && TickerMode.of(context) && _first.context != null) _first.requestFocus();
      });
    }
    _active = active;
  }

  @override
  void dispose() {
    _first.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final now = DateTime.now();
    if (app.shows.isEmpty && app.reminders.isEmpty) {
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
    var firstUsed = false;
    FocusNode? first() {
      if (firstUsed) return null;
      firstUsed = true;
      return _first;
    }

    final up = app.upcoming;
    final live = up.where((a) => a.programme.isLiveAt(now)).toList();
    // Channels that play a followed show around the clock: always on now.
    final liveIds = {for (final a in live) a.channel.id};
    final nonStop = <(String, Channel)>[
      for (final s in app.shows)
        for (final c in withoutCopies(app.nonStop?.of(s) ?? const []))
          if (liveIds.add(c.id)) (s, c)
    ];
    final later = up.where((a) => !a.programme.isLiveAt(now)).take(40).toList();
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1000),
        child: ListView(padding: const EdgeInsets.only(bottom: 40, right: 6, left: 6), children: [
          if (live.isNotEmpty || nonStop.isNotEmpty) ...[
            _heading('On now'),
            for (final a in live) _airing(app, a, now, first()),
            for (final (s, c) in nonStop) _always(s, c, first()),
          ],
          if (app.shows.isNotEmpty) ...[
            _heading('Coming up', 'next 24 hours', app.showsLoading),
            if (later.isEmpty && !app.showsLoading)
              const Padding(
                padding: EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: Text('None of your shows are in the guide for the next 24 hours.',
                    style: Ui.body),
              ),
            for (final a in later) _airing(app, a, now, first()),
          ],
          if (app.reminders.isNotEmpty) ...[
            _heading('Reminders'),
            for (final r in app.reminders) _reminder(app, r, now, first()),
          ],
          if (app.shows.isNotEmpty) ...[
            _heading('Shows you follow'),
            for (final s in app.shows) _show(app, s, now, first()),
          ],
        ]),
      ),
    );
  }

  Widget _heading(String t, [String? sub, bool busy = false]) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 18, 12, 8),
        child: Row(children: [
          Text(t, style: Ui.heading),
          if (sub != null) ...[const SizedBox(width: 10), Text(sub, style: Ui.caption)],
          if (busy) ...[
            const SizedBox(width: 12),
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          ],
        ]),
      );

  Widget _row(
          {required Widget leading,
          required String title,
          required String sub,
          bool live = false,
          Widget? trailing,
          FocusNode? node,
          required VoidCallback onSelect}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: FocusTile(
          focusNode: node,
          onSelect: onSelect,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(children: [
            leading,
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Ui.label.copyWith(fontSize: 17)),
                const SizedBox(height: 3),
                Text(sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Ui.caption.copyWith(fontSize: 14, color: live ? accent : Ui.dim)),
              ]),
            ),
            if (trailing != null) ...[const SizedBox(width: 10), trailing],
          ]),
        ),
      );

  Widget _airing(AppState app, Airing a, DateTime now, FocusNode? node) {
    final live = a.programme.isLiveAt(now);
    return _row(
      leading: ChannelLogo(a.channel.logo, size: 44),
      title: a.programme.title,
      sub: '${whenLabel(a.programme, now)}  ·  ${a.channel.name}',
      live: live,
      node: node,
      trailing: live
          ? const Icon(Icons.play_arrow_rounded, color: accent)
          : app.hasReminder(a.channel, a.programme)
              ? const Icon(Icons.notifications_active_rounded, size: 20, color: accent)
              : null,
      onSelect: () => live
          ? watchChannel(context, a.channel)
          : showProgrammeSheet(context, a.channel, a.programme),
    );
  }

  Widget _always(String show, Channel c, FocusNode? node) => _row(
        leading: ChannelLogo(c.logo, size: 44),
        title: show,
        sub: 'Plays 24/7  ·  ${c.name}',
        live: true,
        node: node,
        trailing: const Icon(Icons.play_arrow_rounded, color: accent),
        onSelect: () => watchChannel(context, c),
      );

  Widget _reminder(AppState app, Reminder r, DateTime now, FocusNode? node) {
    final ch = app.channelById(r.channelId);
    final at = Programme(title: r.title, description: '', start: r.start, end: r.start);
    return _row(
      leading:
          const SizedBox(width: 44, child: Icon(Icons.notifications_active_rounded, color: accent)),
      title: r.title,
      sub: '${whenLabel(at, now).split(' – ').first}${ch == null ? '' : '  ·  ${ch.name}'}',
      node: node,
      trailing: const Text('Remove', style: Ui.caption),
      onSelect: () => app.removeReminder(r),
    );
  }

  Widget _show(AppState app, String s, DateTime now, FocusNode? node) {
    final next = app.airings[s]?.where((a) => a.programme.end.isAfter(now)).firstOrNull;
    final always =
        next != null && next.programme.isLiveAt(now) ? null : app.nonStop?.of(s).firstOrNull;
    return _row(
      leading: const SizedBox(width: 44, child: Icon(Icons.bookmark_rounded, color: Ui.dim)),
      title: s,
      sub: always != null
          ? 'Plays 24/7  ·  ${always.name}'
          : next == null
              ? 'Not in the next 24 hours'
              : '${whenLabel(next.programme, now)}  ·  ${next.channel.name}',
      node: node,
      trailing: const Icon(Icons.chevron_right_rounded, color: Ui.faint),
      onSelect: () => openShow(context, s),
    );
  }
}
