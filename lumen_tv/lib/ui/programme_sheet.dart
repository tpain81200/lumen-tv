import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../models.dart';
import '../my_tv.dart';
import 'live_show.dart';
import 'tv_widgets.dart';

/// "Now · 12 min left", "Today 20:00 – 21:00", "Tomorrow 09:30 – 10:00".
String whenLabel(Programme p, DateTime now) {
  if (p.isLiveAt(now)) return 'On now · until ${hm(p.end)}';
  final days = DateTime(p.start.year, p.start.month, p.start.day)
      .difference(DateTime(now.year, now.month, now.day))
      .inHours;
  final day = days < 12
      ? 'Today'
      : days < 36
          ? 'Tomorrow'
          : '${p.start.day}/${p.start.month}';
  return '$day ${hm(p.start)} – ${hm(p.end)}';
}

/// Plays [ch] full screen; Up/Down there move through its group.
void watchChannel(BuildContext context, Channel ch, [List<Channel>? list]) {
  final app = AppScope.read(context);
  final group = list ?? app.channelsFor(ch.categoryId);
  app.tune(ch, group.any((c) => c.id == ch.id) ? group : app.channelsFor(AppState.allId));
  context.push('/watch');
}

/// About one showing: what it is, then Watch or Remind me, and Follow show.
Future<void> showProgrammeSheet(BuildContext context, Channel ch, Programme p,
    {List<Channel>? list, bool showPage = true}) {
  return showDialog<void>(
    context: context,
    builder: (dialog) {
      final app = AppScope.of(dialog);
      final now = DateTime.now();
      final live = p.isLiveAt(now);
      final following = app.follows(p.title);
      final reminded = app.hasReminder(ch, p);
      void watch() {
        Navigator.pop(dialog);
        watchChannel(context, ch, list);
      }

      return Dialog(
        backgroundColor: Ui.panel,
        insetPadding: const EdgeInsets.all(20),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Ui.rXl), side: const BorderSide(color: Ui.line)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    ChannelLogo(ch.logo, size: 36),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text('${ch.number}  ${ch.name}',
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: Ui.body),
                    ),
                  ]),
                  const SizedBox(height: 14),
                  Text(p.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: Ui.title),
                  const SizedBox(height: 6),
                  Text('${whenLabel(p, now)}  ·  ${p.end.difference(p.start).inMinutes} min',
                      style: Ui.label.copyWith(color: accent)),
                  if (p.description.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(p.description,
                        maxLines: 7, overflow: TextOverflow.ellipsis, style: Ui.body),
                  ],
                  const SizedBox(height: 22),
                  Wrap(spacing: 12, runSpacing: 12, children: [
                    if (live)
                      TvButton(
                          label: 'Watch',
                          icon: Icons.play_arrow_rounded,
                          primary: true,
                          autofocus: true,
                          onPressed: watch)
                    else if (p.start.isAfter(now))
                      TvButton(
                          label: reminded ? 'Reminder set' : 'Remind me',
                          icon: reminded
                              ? Icons.notifications_active_rounded
                              : Icons.notifications_none_rounded,
                          primary: !reminded,
                          autofocus: true,
                          onPressed: () => app.toggleReminder(ch, p)),
                    if (p.title.isNotEmpty)
                      TvButton(
                          label: following ? 'Following' : 'Follow show',
                          icon: following ? Icons.check_rounded : Icons.add_rounded,
                          onPressed: () => app.toggleShow(p.title)),
                    if (!live)
                      TvButton(
                          label: 'Watch channel', icon: Icons.live_tv_rounded, onPressed: watch),
                    if (showPage && p.title.isNotEmpty)
                      TvButton(
                          label: 'Show page',
                          icon: Icons.info_outline_rounded,
                          onPressed: () {
                            Navigator.pop(dialog);
                            openShow(context, showOf(p.title));
                          }),
                  ]),
                ]),
          ),
        ),
      );
    },
  );
}

/// Pops a reminder up over whatever is on screen. "Not now" is selected
/// first, so an OK meant for something else never changes the channel.
class ReminderHost extends StatefulWidget {
  final Widget child;
  const ReminderHost({super.key, required this.child});

  @override
  State<ReminderHost> createState() => _ReminderHostState();
}

class _ReminderHostState extends State<ReminderHost> {
  ValueNotifier<Reminder?>? _due;
  bool _open = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _due ??= AppScope.read(context).dueReminder..addListener(_onDue);
  }

  @override
  void dispose() {
    _due?.removeListener(_onDue);
    super.dispose();
  }

  Future<void> _onDue() async {
    final r = _due?.value;
    if (r == null || _open || !mounted) return;
    final app = AppScope.read(context);
    final router = GoRouter.of(context);
    final ch = app.channelById(r.channelId);
    if (ch == null) {
      _due!.value = null;
      return;
    }
    _open = true;
    Timer? close;
    var nobody = false;
    final watch = await showGeneralDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Not now',
      barrierColor: const Color(0x33000000),
      transitionDuration: Ui.medium,
      transitionBuilder: (c, a, _, child) => SlideTransition(
        position: Tween(begin: const Offset(0, -0.1), end: Offset.zero)
            .animate(CurvedAnimation(parent: a, curve: Ui.ease)),
        child: FadeTransition(opacity: a, child: child),
      ),
      pageBuilder: (c, _, __) {
        close ??= Timer(const Duration(seconds: 30), () {
          nobody = true; // other devices still ask
          if (c.mounted) Navigator.pop(c);
        });
        final started = !r.start.isAfter(DateTime.now());
        return SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Material(
              color: Colors.transparent,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 620),
                margin: const EdgeInsets.all(20),
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Ui.panel,
                  borderRadius: BorderRadius.circular(Ui.rXl),
                  border: Border.all(color: Ui.lineStrong),
                  boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 40)],
                ),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        ChannelLogo(ch.logo, size: 48),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(started ? 'On now' : 'Starting now',
                                style: Ui.label.copyWith(color: accent)),
                            Text(r.title,
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: Ui.heading),
                            Text(ch.name,
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: Ui.caption),
                          ]),
                        ),
                      ]),
                      const SizedBox(height: 16),
                      Row(children: [
                        TvButton(
                            label: 'Watch',
                            icon: Icons.play_arrow_rounded,
                            primary: true,
                            onPressed: () => Navigator.pop(c, true)),
                        const SizedBox(width: 12),
                        TvButton(
                            label: 'Not now',
                            autofocus: true,
                            onPressed: () => Navigator.pop(c, false)),
                      ]),
                    ]),
              ),
            ),
          ),
        );
      },
    );
    close?.cancel();
    _open = false;
    _due?.value = null;
    // Answered here (Back counts): no need to ask on the other devices too.
    if (!nobody) app.removeReminder(r);
    if (watch != true || !mounted) return;
    // Back to the pages first: a movie on screen then hands the player back.
    router.go('/');
    final group = app.channelsFor(ch.categoryId);
    app.tune(ch, group.isEmpty ? app.channelsFor(AppState.allId) : group);
    WidgetsBinding.instance.addPostFrameCallback((_) => router.push('/watch'));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
