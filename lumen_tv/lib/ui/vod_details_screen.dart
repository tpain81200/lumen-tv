import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../server_api.dart' show NeedsLogin;
import '../sources/net.dart';
import '../vod/vod_data.dart';
import 'live_show.dart';
import 'tv_widgets.dart';
import 'vod_widgets.dart';

/// A movie's or series' page: artwork, what it's about, Play/Resume, and for
/// series the seasons and their episodes.
class VodDetailsScreen extends StatefulWidget {
  final VodTitle title;
  const VodDetailsScreen({super.key, required this.title});

  @override
  State<VodDetailsScreen> createState() => _VodDetailsScreenState();
}

class _VodDetailsScreenState extends State<VodDetailsScreen> {
  VodDetails? _d;
  String? _error;
  int _season = 0;
  int _seenWatched = -1;
  bool _active = true;
  bool _waiting = false;
  final _play = FocusNode(debugLabel: 'details-play');
  final _scroll = ScrollController();

  late final ValueNotifier<int> _watched = AppScope.read(context).vodWatched;

  @override
  void initState() {
    super.initState();
    // Back up on Play: the whole description again, not just the button.
    _play.addListener(() {
      if (!_play.hasFocus) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients && _scroll.offset > 0) {
          _scroll.animateTo(0, duration: const Duration(milliseconds: 260), curve: Ui.ease);
        }
      });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _watched.addListener(_onWatched);
      _load();
    });
  }

  /// Something was watched (the player just closed): show the new places.
  void _onWatched() {
    if (mounted && _d != null && _watched.value != _seenWatched) _load(quiet: true);
  }

  @override
  void dispose() {
    _watched.removeListener(_onWatched);
    _play.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Back from the player: show where things were left off now. After a
  /// page reload, also waits for the server's status before loading.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    if (_waiting && app.vod != null) {
      _waiting = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
    final active = TickerMode.of(context);
    if (active && !_active && _d != null) {
      final w = AppScope.read(context).vodWatched.value;
      if (w != _seenWatched) _load(quiet: true);
    }
    _active = active;
  }

  Future<void> _load({bool quiet = false}) async {
    final app = AppScope.read(context);
    final repo = app.vod;
    _seenWatched = app.vodWatched.value;
    if (repo == null) {
      // Just reloaded: the server's status isn't in yet.
      if (app.signedIn == true &&
          (app.loading || app.serverStatus.isEmpty || app.library == null)) {
        _waiting = true;
        return;
      }
      setState(() => _error = 'Movies and series aren\'t available on this service.');
      return;
    }
    try {
      final d = await repo.details(widget.title);
      if (!mounted) return;
      final firstLoad = _d == null;
      setState(() {
        _d = d;
        _error = null;
        final up = d.nextUp;
        if (firstLoad && up != null) {
          _season = d.seasons.indexWhere((s) => s.number == up.season).clamp(0, d.seasons.length);
        }
      });
      if (firstLoad || !quiet) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _play.context != null) _play.requestFocus();
        });
      }
    } on NeedsLogin {
      app.signedIn = false;
      app.notifyListeners();
    } catch (e) {
      if (mounted && !quiet) setState(() => _error = describeError(e));
    }
  }

  void _start({VodEpisode? episode, required bool resume}) {
    final d = _d;
    if (d == null) return;
    final int at;
    if (episode != null) {
      at = resume && !episode.watched ? (episode.pos ?? 0) : 0;
    } else {
      final done = (d.pos ?? 0) > (d.dur ?? d.duration) * 0.95 && (d.dur ?? d.duration) > 0;
      at = resume && !done ? (d.pos ?? 0) : 0;
    }
    context.push('/play',
        extra:
            VodPlayRequest(d.title, episode: episode, details: d, startAt: at < 10 ? 0 : at - 3));
  }

  void _close() => context.canPop() ? context.pop() : context.go('/');

  @override
  Widget build(BuildContext context) {
    final compact = isCompact(context);
    final d = _d;
    final t = d?.title ?? widget.title;
    final body = d == null
        ? Center(
            child: _error != null
                ? Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.cloud_off_rounded, size: 44, color: Ui.faint),
                    const SizedBox(height: 14),
                    Text(_error!, style: Ui.body, textAlign: TextAlign.center),
                    const SizedBox(height: 18),
                    TvButton(
                        label: 'Try again',
                        icon: Icons.refresh_rounded,
                        autofocus: true,
                        onPressed: _load),
                  ])
                : const CircularProgressIndicator(),
          )
        : (compact ? _phone(d) : _tv(d));
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.backspace): _close,
      },
      child: Scaffold(
        backgroundColor: Ui.bg,
        body: Stack(fit: StackFit.expand, children: [
          if (!compact) _backdrop(d?.backdrop ?? t.backdrop, t.poster),
          body,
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

  Widget _backdrop(String? url, String? poster) => Stack(fit: StackFit.expand, children: [
        Align(
          alignment: Alignment.topRight,
          child: FractionallySizedBox(
            widthFactor: 0.78,
            heightFactor: 0.86,
            child: url != null
                ? Feathered(
                    left: 0.5,
                    bottom: 0.45,
                    child: Artwork(url,
                        alignment: Alignment.topCenter,
                        cacheWidth: 1600,
                        fallback: const SizedBox()))
                : Opacity(
                    opacity: 0.35,
                    child: Artwork(poster,
                        alignment: Alignment.topCenter,
                        cacheWidth: 200,
                        fallback: const SizedBox()),
                  ),
          ),
        ),
        // Keeps text readable over bright artwork.
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [Color(0xCC080B11), Color(0x00080B11)],
              stops: [0.25, 0.7],
            ),
          ),
        ),
      ]);

  // ---------------------------------------------------------------- pieces

  List<String> _meta(VodDetails d) {
    final t = d.title;
    return [
      t.year ?? (d.date?.split('-').first ?? ''),
      if (d.seasons.isNotEmpty)
        '${d.seasons.where((s) => s.number > 0).length} season${d.seasons.where((s) => s.number > 0).length == 1 ? '' : 's'}'
      else
        runtime(d.duration),
      d.genre.split(',').take(3).map((g) => g.trim()).join(', '),
    ];
  }

  String _credits(VodDetails d) => [
        if (d.cast.trim().isNotEmpty)
          'Starring ${d.cast.split(',').take(4).map((s) => s.trim()).join(', ')}',
        if (d.director.trim().isNotEmpty) 'Directed by ${d.director.trim()}',
      ].join('    ');

  Widget _buttons(VodDetails d) {
    final buttons = <Widget>[];
    String? note;
    double? progress;
    if (d.seasons.isEmpty) {
      final len = (d.dur ?? 0) > 0 ? d.dur! : d.duration;
      final pos = d.pos ?? 0;
      final resumable = pos > 60 && (len == 0 || pos < len * 0.95);
      if (resumable) {
        buttons.add(TvButton(
            label: 'Resume',
            icon: Icons.play_arrow_rounded,
            primary: true,
            focusNode: _play,
            onPressed: () => _start(resume: true)));
        buttons.add(TvButton(
            label: 'Start over',
            icon: Icons.replay_rounded,
            onPressed: () => _start(resume: false)));
        if (len > 0) {
          progress = pos / len;
          note = len - pos >= 60 ? '${runtime(len - pos)} left' : 'Less than a minute left';
        }
      } else {
        buttons.add(TvButton(
            label: 'Play',
            icon: Icons.play_arrow_rounded,
            primary: true,
            focusNode: _play,
            onPressed: () => _start(resume: false)));
      }
    } else {
      final up = d.nextUp;
      if (up != null) {
        final inProgress = (up.pos ?? 0) > 60 && !up.watched;
        buttons.add(TvButton(
          label: '${inProgress ? 'Resume' : 'Play'} ${up.label}',
          icon: Icons.play_arrow_rounded,
          primary: true,
          focusNode: _play,
          onPressed: () => _start(episode: up, resume: true),
        ));
        if (inProgress) {
          progress = up.progress;
          note = up.title;
        } else {
          note = up.title;
        }
      }
    }
    if (d.seasons.isNotEmpty) buttons.add(FollowButton(d.title.title));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 14, runSpacing: 12, children: buttons),
      if (note != null || progress != null) ...[
        const SizedBox(height: 14),
        Row(mainAxisSize: MainAxisSize.min, children: [
          if (progress != null) ...[
            SizedBox(width: 160, child: ProgressLine(progress)),
            const SizedBox(width: 12)
          ],
          if (note != null)
            Flexible(
                child: Text(note, style: Ui.caption, maxLines: 1, overflow: TextOverflow.ellipsis)),
        ]),
      ],
    ]);
  }

  Widget _info(VodDetails d, {required double titleSize}) {
    final credits = _credits(d);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Tag(d.seasons.isEmpty ? 'MOVIE' : 'SERIES'),
      const SizedBox(height: 14),
      Text(d.title.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Ui.display.copyWith(fontSize: titleSize)),
      const SizedBox(height: 14),
      MetaLine(rating: d.title.rating, parts: _meta(d)),
      if (d.plot.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(d.plot,
            maxLines: 5, overflow: TextOverflow.ellipsis, style: Ui.body.copyWith(fontSize: 17)),
      ],
      if (credits.isNotEmpty) ...[
        const SizedBox(height: 12),
        Text(credits,
            maxLines: 2, overflow: TextOverflow.ellipsis, style: Ui.caption.copyWith(fontSize: 14)),
      ],
      const SizedBox(height: 26),
      _buttons(d),
    ]);
  }

  Widget _seasonPills(VodDetails d) => SizedBox(
        height: 48,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          itemCount: d.seasons.length,
          separatorBuilder: (_, __) => const SizedBox(width: 10),
          itemBuilder: (context, i) => _Pill(
            label: d.seasons[i].name,
            selected: i == _season,
            onFocus: () => setState(() => _season = i),
          ),
        ),
      );

  Widget _episodeRow(VodDetails d) {
    final eps = d.seasons[_season.clamp(0, d.seasons.length - 1)].episodes;
    return SizedBox(
      height: 290,
      child: ListView.separated(
        key: ValueKey('season$_season'),
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsets.symmetric(vertical: 14),
        itemCount: eps.length,
        separatorBuilder: (_, __) => const SizedBox(width: 20),
        itemBuilder: (context, i) => _EpisodeCard(
          eps[i],
          width: 300,
          onSelect: () => _start(episode: eps[i], resume: true),
        ),
      ),
    );
  }

  /// The channels showing it now and later.
  Widget _live(VodDetails d, {double top = 0}) => Padding(
        padding: EdgeInsets.only(top: top),
        child: Builder(
          builder: (section) => Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: (f) {
              if (f) settleRow(section, alignment: 1);
            },
            child: LiveAirings(title: d.title.title, year: d.title.year, movie: !d.title.isSeries),
          ),
        ),
      );

  Widget _tv(VodDetails d) {
    return ListView(
      controller: _scroll,
      clipBehavior: Clip.none,
      padding: const EdgeInsets.fromLTRB(64, 56, 48, 48),
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(
              minHeight: MediaQuery.sizeOf(context).height * (d.seasons.isEmpty ? 0.7 : 0.5)),
          child: Align(
            alignment: Alignment.bottomLeft,
            child: SizedBox(width: 700, child: _info(d, titleSize: 46)),
          ),
        ),
        _live(d, top: 36),
        if (d.seasons.isNotEmpty) ...[
          const SizedBox(height: 28),
          // Entering the seasons or episodes lifts the whole section, episode
          // titles and plots included, to the bottom of the screen; the
          // default only reveals the focused picture and leaves the text off.
          Builder(
            builder: (section) => Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onFocusChange: (f) {
                if (f) settleRow(section, alignment: 1);
              },
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                FocusTraversalGroup(child: _seasonPills(d)),
                const SizedBox(height: 4),
                FocusTraversalGroup(child: _episodeRow(d)),
              ]),
            ),
          ),
        ],
      ],
    );
  }

  Widget _phone(VodDetails d) {
    final eps = d.seasons.isEmpty
        ? const <VodEpisode>[]
        : d.seasons[_season.clamp(0, d.seasons.length - 1)].episodes;
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(fit: StackFit.expand, children: [
            Artwork(d.backdrop ?? d.title.backdrop ?? d.title.poster,
                cacheWidth: 900, alignment: Alignment.topCenter),
            const DecoratedBox(decoration: BoxDecoration(gradient: Ui.scrimBottom)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: _info(d, titleSize: 30),
        ),
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 0, 12), child: _live(d)),
        if (d.seasons.isNotEmpty) ...[
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _seasonPills(d)),
          const SizedBox(height: 8),
          for (final e in eps)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: FocusTile(
                onSelect: () => _start(episode: e, resume: true),
                padding: const EdgeInsets.all(8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 140, child: _Still(e, height: 79)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${e.number}. ${e.title}',
                          maxLines: 2, overflow: TextOverflow.ellipsis, style: Ui.label),
                      const SizedBox(height: 4),
                      Text(e.plot, maxLines: 2, overflow: TextOverflow.ellipsis, style: Ui.caption),
                    ]),
                  ),
                ]),
              ),
            ),
          const SizedBox(height: 24),
        ],
      ],
    );
  }
}

class _Pill extends StatefulWidget {
  final String label;
  final bool selected;
  final VoidCallback onFocus;
  const _Pill({required this.label, required this.selected, required this.onFocus});

  @override
  State<_Pill> createState() => _PillState();
}

class _PillState extends State<_Pill> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final lit = _focused;
    return Focus(
      onFocusChange: (f) {
        setState(() => _focused = f);
        if (f) widget.onFocus();
      },
      child: GestureDetector(
        onTap: widget.onFocus,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: AnimatedContainer(
            duration: Ui.fast,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
            decoration: BoxDecoration(
              color:
                  lit ? Ui.text : (widget.selected ? const Color(0x24FFFFFF) : Colors.transparent),
              borderRadius: BorderRadius.circular(999),
              border:
                  Border.all(color: lit || widget.selected ? Colors.transparent : Ui.lineStrong),
            ),
            child: Text(widget.label,
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: lit ? Ui.bg : (widget.selected ? Ui.text : Ui.dim))),
          ),
        ),
      ),
    );
  }
}

class _Still extends StatelessWidget {
  final VodEpisode e;
  final double height;
  const _Still(this.e, {required this.height});

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(Ui.rSm),
        child: SizedBox(
          height: height,
          child: Stack(fit: StackFit.expand, children: [
            Artwork(e.still,
                cacheWidth: 600,
                fallback: const ColoredBox(
                    color: Ui.raised, child: Icon(Icons.movie_outlined, color: Ui.faint))),
            if (e.progress != null)
              Positioned(left: 8, right: 8, bottom: 8, child: ProgressLine(e.progress!, height: 3)),
            if (e.watched)
              const Positioned(
                right: 8,
                top: 8,
                child: Icon(Icons.check_circle_rounded, size: 20, color: Ui.accentBright),
              ),
          ]),
        ),
      );
}

class _EpisodeCard extends StatefulWidget {
  final VodEpisode e;
  final double width;
  final VoidCallback onSelect;
  const _EpisodeCard(this.e, {required this.width, required this.onSelect});

  @override
  State<_EpisodeCard> createState() => _EpisodeCardState();
}

class _EpisodeCardState extends State<_EpisodeCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final e = widget.e;
    final h = widget.width * 9 / 16;
    return SizedBox(
      width: widget.width,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        LiftCard(
          width: widget.width,
          height: h,
          lift: 1.05,
          onSelect: widget.onSelect,
          onFocusChange: (f) => setState(() => _focused = f),
          child: _Still(e, height: h),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Text('${e.number}',
              style: Ui.label.copyWith(color: _focused ? Ui.accentBright : Ui.faint)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(e.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Ui.label.copyWith(color: _focused ? Ui.text : Ui.dim)),
          ),
          if (e.length > 0) Text(runtime(e.length), style: Ui.caption),
        ]),
        const SizedBox(height: 4),
        AnimatedOpacity(
          opacity: _focused ? 1 : 0.6,
          duration: Ui.fast,
          child: Text(e.plot,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Ui.caption.copyWith(height: 1.35)),
        ),
      ]),
    );
  }
}
