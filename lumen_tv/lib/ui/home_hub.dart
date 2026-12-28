import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../models.dart';
import '../on_now.dart';
import '../pictures.dart';
import '../vod/vod_data.dart';
import 'shell.dart';
import 'show_picture.dart';
import 'tv_widgets.dart';
import 'vod_browse_screen.dart' show openTitle;
import 'vod_widgets.dart';

/// What the big area at the top shows: a channel, or a movie/series.
class _Spot {
  final Channel? channel;
  final VodTitle? title;
  const _Spot.channel(this.channel) : title = null;
  const _Spot.title(this.title) : channel = null;
}

/// Home: what's on now in the big preview (the channel playing, or a
/// favourite), then rows: favourite channels with what they're showing,
/// suggested channels, games being played, films and shows on now, and popular
/// movies and series. The preview follows
/// the remote; Up from the first row returns to Watch.
class HomeHub extends StatefulWidget {
  const HomeHub({super.key});

  @override
  State<HomeHub> createState() => _HomeHubState();
}

class _HomeHubState extends State<HomeHub> {
  final _spot = ValueNotifier<_Spot?>(null);
  final _watch = FocusNode(debugLabel: 'home-watch');
  late final Timer _clock;
  DateTime _now = DateTime.now();
  bool _active = false;
  FocusNode? _last;

  VodHome? _movies;
  VodHome? _series;
  String? _vodFor;
  int _seenWatched = -1;
  ValueNotifier<int>? _watched;

  /// Channels whose listings Home has asked for (once each; the app keeps them).
  final Set<String> _guideAsked = {};

  /// Suggested channels, kept as they are while Home is on screen so cards
  /// don't move about; worked out again on each visit and when lists load.
  List<Channel>? _suggested;
  Object? _suggestedFor;

  /// Games, films and shows on now. Like the suggestions, they stay put while
  /// one of the cards is focused.
  OnNow? _on;
  DateTime? _onAt;
  Object? _onFor;
  bool _onAsking = false;

  Future<void> _loadOnNow() async {
    final app = AppScope.read(context);
    final lib = app.library;
    if (_onAsking || lib == null) return;
    _onAsking = true;
    if (!identical(_onFor, lib)) _on = null; // another service's
    _onFor = lib;
    _onAt = DateTime.now();
    final r = await app.onNow();
    _onAsking = false;
    if (!mounted) return;
    if (r != null && identical(app.library, lib)) setState(() => _on = r);
    if (r?.more ?? false) _onAt = DateTime.now().subtract(const Duration(minutes: 4, seconds: 40));
  }

  bool _scoring = false;

  /// New scores on the same cards, which stay where they are.
  Future<void> _loadScores() async {
    if (_scoring || !_active || !(_on?.games.any((g) => g.airing.programme.isLiveAt(_now)) ?? false)) {
      return;
    }
    _scoring = true;
    final s = await AppScope.read(context).scoresNow();
    _scoring = false;
    if (mounted && s != null && _on != null) setState(() => _on = _on!.scored(s));
  }

  void _freshenOnNow() {
    final at = _onAt;
    if (!_active || (at != null && DateTime.now().difference(at).inMinutes < 5)) return;
    if (at != null && !isCompact(context) && !_watch.hasFocus && _spot.value?.channel != null) return;
    unawaited(_loadOnNow());
  }

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
      _freshenOnNow();
      unawaited(_loadScores());
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    _watched?.removeListener(_loadVod);
    _spot.dispose();
    _watch.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    _watched ??= app.vodWatched..addListener(_loadVod);
    final key = '${app.serviceId}|${app.direct}|${app.vod != null}';
    final active = TickerMode.of(context);
    if (active && (key != _vodFor || app.vodWatched.value != _seenWatched)) _loadVod();
    if (active && !_active) {
      _suggested = null;
      _onAt = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !TickerMode.of(context)) return;
        final l = _last;
        if (l != null && l.context != null && l.canRequestFocus) {
          l.requestFocus();
        } else if (_watch.context != null) {
          _watch.requestFocus();
        }
      });
    }
    if (!active && _active) _last = FocusManager.instance.primaryFocus;
    _active = active;
  }

  Future<void> _loadVod() async {
    if (!mounted) return;
    final app = AppScope.read(context);
    final repo = app.vod;
    _vodFor = '${app.serviceId}|${app.direct}|${repo != null}';
    _seenWatched = app.vodWatched.value;
    if (app.direct) _onAt = null; // popularity may have changed
    if (repo == null) {
      setState(() => _movies = _series = null);
      return;
    }
    try {
      final r = await Future.wait([repo.home(VodKind.movie), repo.home(VodKind.series)]);
      if (mounted) {
        setState(() {
          _movies = r[0];
          _series = r[1];
        });
      }
    } catch (_) {}
  }

  /// Home shows its own channels (favourites, or the first of All), which
  /// needn't be in the group the guide last fetched: ask for their listings.
  void _askGuide(AppState app, Iterable<Channel> channels) {
    var asked = false;
    for (final c in channels) {
      if (c.epgId == null || app.programmesFor(c).isNotEmpty || !_guideAsked.add(c.id)) continue;
      asked = true;
      unawaited(app.guideFor(c).then((l) {
        if (l.isEmpty) _guideAsked.remove(c.id); // try again on a later visit
      }));
    }
    if (asked) {
      Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() {});
      });
    }
  }

  /// The channel the preview features when nothing below is focused.
  Channel? _featured(AppState app) =>
      app.playback.current ??
      app.channelsFor(AppState.favId).firstOrNull ??
      app.channelsFor(AppState.allId).firstOrNull;

  /// Whether what's on now has to be asked for: a new visit, or another list.
  bool _needOnNow(AppState app) =>
      _active && !_onAsking && (_onAt == null || !identical(_onFor, app.library));

  List<Channel> _favourites(AppState app) {
    final favs = app.channelsFor(AppState.favId);
    return favs.isNotEmpty ? favs : app.channelsFor(AppState.allId).take(20).toList();
  }

  void _watchChannel(Channel ch, List<Channel> list) {
    final app = AppScope.read(context);
    app.tune(ch, list);
    context.push('/watch');
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final compact = isCompact(context);
    if (app.library == null) {
      return Center(
        child: app.error != null
            ? Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.cloud_off_rounded, size: 44, color: Ui.faint),
                const SizedBox(height: 12),
                Text(app.error!, style: Ui.body, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                TvButton(
                    label: 'Try again',
                    icon: Icons.refresh_rounded,
                    autofocus: true,
                    onPressed: app.reload),
              ])
            : const CircularProgressIndicator(),
      );
    }
    final favs = _favourites(app);
    final featured0 = _featured(app);
    _askGuide(app, [if (featured0 != null) featured0, ...favs]);
    final basis = (app.topics, app.airings);
    if (_suggested == null || _suggestedFor != basis) {
      _suggestedFor = basis;
      _suggested = app.suggestions();
    }
    if (_needOnNow(app)) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _loadOnNow() : null);
    _askGuide(app, _suggested!);
    List<OnNowCard> still(List<OnNowCard>? l) =>
        [for (final c in l ?? const <OnNowCard>[]) if (c.airing.programme.isLiveAt(_now)) c];
    // One card for each show: your favourites always, then games, and so on.
    final hasFavs = app.channelsFor(AppState.favId).isNotEmpty;
    final once = OnceEach();
    if (hasFavs) {
      for (final c in favs) {
        once.keep(c, app.nowOn(c, _now));
      }
    }
    final games = still(_on?.games).where(once.card).toList();
    final suggested = _suggested!.where((c) {
      final p = app.nowOn(c, _now);
      return p != null && once.channel(c, p);
    }).take(20).toList();
    final movies = still(_on?.movies).where(once.card).take(20).toList();
    final shows = still(_on?.shows).where(once.card).take(20).toList();
    Widget onNowRow(String key, String label, List<OnNowCard> cards) {
      final channels = [for (final c in cards) c.channel];
      return _ChannelRow(
        key: ValueKey(key),
        label: label,
        channels: channels,
        cards: cards,
        now: _now,
        width: compact ? 200 : 236,
        onSelect: (ch) => _watchChannel(ch, channels),
        onFocus: (ch) {
          _spot.value = _Spot.channel(ch);
          _askGuide(app, [ch]);
        },
      );
    }

    final w = compact ? 108.0 : 132.0;
    const favHint = 'Hold OK on a channel to make it a favourite';
    final rows = <Widget>[
      if (hasFavs || suggested.isEmpty)
        _ChannelRow(
          key: const ValueKey('channels'),
          label: hasFavs ? 'Favourite channels' : 'Channels',
          hint: hasFavs ? null : favHint,
          channels: favs,
          now: _now,
          width: compact ? 200 : 236,
          onSelect: (ch) => _watchChannel(ch, favs),
          onFocus: (ch) => _spot.value = _Spot.channel(ch),
        ),
      if (suggested.isNotEmpty)
        _ChannelRow(
          key: const ValueKey('suggested'),
          label: 'Suggested channels',
          hint: hasFavs ? null : favHint,
          channels: suggested,
          now: _now,
          width: compact ? 200 : 236,
          onSelect: (ch) => _watchChannel(ch, suggested),
          onFocus: (ch) => _spot.value = _Spot.channel(ch),
        ),
      if (games.isNotEmpty) onNowRow('games', 'Live games', games),
      if (movies.isNotEmpty) onNowRow('on-movies', 'Popular movies on now', movies),
      if (shows.isNotEmpty) onNowRow('on-shows', 'Popular shows on now', shows),
      if (_movies != null && _movies!.popular.isNotEmpty)
        PosterRow(
          key: const ValueKey('movies'),
          label: 'Popular movies',
          items: _movies!.popular,
          posterWidth: w,
          onSelect: (t) => openTitle(context, t),
          onFocus: (t) => _spot.value = _Spot.title(t),
          onSeeAll: () => ShellScope.of(context)?.goPage(moviesPage),
        ),
      if (_series != null && _series!.popular.isNotEmpty)
        PosterRow(
          key: const ValueKey('series'),
          label: 'Popular series',
          items: _series!.popular,
          posterWidth: w,
          onSelect: (t) => openTitle(context, t),
          onFocus: (t) => _spot.value = _Spot.title(t),
          onSeeAll: () => ShellScope.of(context)?.goPage(seriesPage),
        ),
    ];
    final featured = _featured(app);
    final list = ListView(padding: const EdgeInsets.only(bottom: 40), children: rows);
    if (compact) {
      return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        if (featured != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            child: _Hero(
              spot: _Spot.channel(featured),
              featured: featured,
              now: _now,
              watchNode: _watch,
              compact: true,
              onWatch: () => _watchChannel(featured, favs),
              onGuide: () => ShellScope.of(context)?.goPage(guidePage),
            ),
          ),
        ...rows,
      ]);
    }
    return LayoutBuilder(builder: (context, c) {
      final heroH = (c.maxHeight * 0.48).clamp(240.0, 440.0);
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          height: heroH,
          child: ValueListenableBuilder<_Spot?>(
            valueListenable: _spot,
            builder: (context, spot, _) => _Hero(
              spot: spot ?? (featured == null ? null : _Spot.channel(featured)),
              featured: featured,
              now: _now,
              watchNode: _watch,
              onWatch: featured == null ? null : () => _watchChannel(featured, favs),
              onGuide: () => ShellScope.of(context)?.goPage(guidePage),
              onFocusButtons: () => _spot.value = null,
            ),
          ),
        ),
        Expanded(
          child: ShaderMask(
            shaderCallback: (r) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x00FFFFFF), Color(0xFFFFFFFF)],
              stops: [0, 0.05],
            ).createShader(r),
            blendMode: BlendMode.dstIn,
            child: list,
          ),
        ),
      ]);
    });
  }
}

/// The big area at the top. Shows the live picture when the featured channel
/// is the one playing; Watch and Guide only for the featured channel.
class _Hero extends StatelessWidget {
  final _Spot? spot;
  final Channel? featured;
  final DateTime now;
  final FocusNode watchNode;
  final VoidCallback? onWatch;
  final VoidCallback onGuide;
  final VoidCallback? onFocusButtons;
  final bool compact;

  const _Hero({
    required this.spot,
    required this.featured,
    required this.now,
    required this.watchNode,
    required this.onWatch,
    required this.onGuide,
    this.onFocusButtons,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = spot;
    final ch = s?.channel;
    final t = s?.title;
    final isFeatured = ch != null && ch.id == featured?.id;
    final playing = ch != null && app.playback.current?.id == ch.id && app.playback.error == null;

    Widget picture;
    if (playing && !compact) {
      picture = Feathered(
        left: 0.35,
        bottom: 0.3,
        child: AbsorbPointer(child: app.playback.view(fit: BoxFit.cover)),
      );
    } else if (t?.backdrop != null) {
      picture = Feathered(
        child: Artwork(t!.backdrop,
            alignment: Alignment.topCenter, cacheWidth: 1280, fallback: const SizedBox()),
      );
    } else if (t != null) {
      picture = _PosterGlow(t.poster, t.title);
    } else if (ch != null) {
      picture = ListenableBuilder(
        listenable: app.pictures,
        builder: (context, _) => _channelPicture(app.artFor(ch, app.nowOn(ch, now)), ch),
      );
    } else {
      picture = const SizedBox();
    }

    final text = ch != null
        ? _channelText(app, ch, isFeatured)
        : (t != null ? _titleText(t) : const SizedBox());
    if (compact) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (playing)
          ClipRRect(
            borderRadius: BorderRadius.circular(Ui.rLg),
            child:
                AspectRatio(aspectRatio: 16 / 9, child: AbsorbPointer(child: app.playback.view())),
          ),
        const SizedBox(height: 12),
        text,
        const SizedBox(height: 16),
        _buttons(true),
      ]);
    }
    return Stack(fit: StackFit.expand, children: [
      Align(
        alignment: Alignment.topRight,
        child: FractionallySizedBox(
          widthFactor: 0.62,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 380),
            child: KeyedSubtree(
                key: ValueKey(playing ? 'live' : (t?.id ?? ch?.id ?? '-')), child: picture),
          ),
        ),
      ),
      Align(
        alignment: Alignment.bottomLeft,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 0, 18),
          child: SizedBox(
            width: 620,
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  text,
                  const SizedBox(height: 18),
                  _buttons(isFeatured || s == null),
                ]),
          ),
        ),
      ),
    ]);
  }

  /// What's on [ch], when it isn't the one playing.
  Widget _channelPicture(ShowArt? art, Channel ch) {
    final pic = art?.picture;
    if (art != null && art.teams.length == 2) {
      return Feathered(child: GamePicture(art.teams[0], art.teams[1]));
    }
    if (pic == null) return _LogoGlow(ch);
    if (art!.tall) return _PosterGlow(pic, ch.name);
    return Feathered(
      child: SizedBox.expand(
          child: Artwork(pic,
              alignment: Alignment.topCenter, cacheWidth: 1280, fallback: const SizedBox())),
    );
  }

  Widget _channelText(AppState app, Channel ch, bool isFeatured) {
    final p = app.nowOn(ch, now);
    final next = app.programmesFor(ch).where((x) => x.start.isAfter(now)).firstOrNull;
    final left = p == null ? 0 : p.end.difference(now).inMinutes;
    return Column(
      key: ValueKey('ch${ch.id}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(color: Ui.live, borderRadius: BorderRadius.circular(5)),
            child: const Text('LIVE',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 0.6)),
          ),
          const SizedBox(width: 10),
          ChannelLogo(ch.logo, size: 28),
          const SizedBox(width: 8),
          Flexible(
            child: Text('${ch.number}  ${ch.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Ui.label.copyWith(color: Ui.dim)),
          ),
        ]),
        const SizedBox(height: 12),
        Text(p?.title ?? ch.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: Ui.display),
        const SizedBox(height: 10),
        if (p != null) ...[
          Row(children: [
            Text('${hm(p.start)} – ${hm(p.end)}', style: Ui.body.copyWith(color: Ui.text)),
            const SizedBox(width: 12),
            SizedBox(width: 140, child: ProgressLine(p.progressAt(now))),
            const SizedBox(width: 12),
            Text(left > 0 ? '$left min left' : 'ending', style: Ui.caption.copyWith(fontSize: 14)),
          ]),
          if (p.description.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(p.description, maxLines: 2, overflow: TextOverflow.ellipsis, style: Ui.body),
          ],
        ] else
          const Text('No programme info', style: Ui.body),
        if (next != null) ...[
          const SizedBox(height: 8),
          Text('Next  ${hm(next.start)}  ${next.title}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Ui.caption.copyWith(fontSize: 14)),
        ],
      ],
    );
  }

  /// Watch/Guide stay in place (and focusable) whatever the preview shows,
  /// so Up from the first row always lands on them.
  Widget _buttons(bool show) => AnimatedOpacity(
        opacity: show ? 1 : 0,
        duration: Ui.fast,
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (f) {
            if (f) onFocusButtons?.call();
          },
          child: Row(children: [
            TvButton(
                label: 'Watch',
                icon: Icons.play_arrow_rounded,
                primary: true,
                focusNode: watchNode,
                autofocus: true,
                onPressed: onWatch),
            const SizedBox(width: 12),
            TvButton(label: 'Guide', icon: Icons.view_timeline_rounded, onPressed: onGuide),
          ]),
        ),
      );

  Widget _titleText(VodTitle t) => Column(
        key: ValueKey('t${t.kind.name}${t.id}'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Tag(t.isSeries ? 'SERIES' : 'MOVIE'),
            if (t.season != null) ...[
              const SizedBox(width: 8),
              Tag(t.season! > 0 ? 'S${t.season} E${t.episode}' : 'SPECIAL', color: Ui.text),
            ],
          ]),
          const SizedBox(height: 12),
          Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: Ui.display),
          const SizedBox(height: 10),
          MetaLine(
              rating: t.rating,
              parts: [t.year ?? '', (t.genre ?? '').split(',').take(2).join(', ')]),
          if ((t.plot ?? '').isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(t.plot!, maxLines: 2, overflow: TextOverflow.ellipsis, style: Ui.body),
          ],
          if (t.progress != null) ...[
            const SizedBox(height: 12),
            SizedBox(width: 220, child: ProgressLine(t.progress!)),
          ],
        ],
      );
}

/// No wide picture: the poster as a card, on a soft glow.
class _PosterGlow extends StatelessWidget {
  final String? poster;
  final String title;
  const _PosterGlow(this.poster, this.title);

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0.2, -0.1),
              radius: 0.9,
              colors: [Color(0x262EC4B6), Color(0x00080B11)],
            ),
          ),
        ),
        Align(
          alignment: const Alignment(0.2, -0.1),
          child: FractionallySizedBox(
            heightFactor: 0.88,
            child: AspectRatio(
              aspectRatio: 2 / 3,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Ui.rLg),
                  boxShadow: const [
                    BoxShadow(color: Color(0xAA000000), blurRadius: 30, offset: Offset(0, 14))
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Ui.rLg),
                  child: Artwork(poster, cacheWidth: 400, fallback: PosterFallback(title)),
                ),
              ),
            ),
          ),
        ),
      ]);
}

/// A channel with no live picture: its logo, large, on a soft glow.
class _LogoGlow extends StatelessWidget {
  final Channel ch;
  const _LogoGlow(this.ch);

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0.3, -0.2),
              radius: 0.9,
              colors: [Color(0x332EC4B6), Color(0x00080B11)],
            ),
          ),
        ),
        Align(
          alignment: const Alignment(0.3, -0.2),
          child: Opacity(opacity: 0.9, child: ChannelLogo(ch.logo, size: 150)),
        ),
      ]);
}

/// A row of live channels: logo, name, what's on and how far through it is.
class _ChannelRow extends StatefulWidget {
  final String label;
  final String? hint;
  final List<Channel> channels;

  /// What each of [channels] is here for (null: whatever it's showing).
  final List<OnNowCard>? cards;
  final DateTime now;
  final double width;
  final void Function(Channel) onSelect;
  final void Function(Channel) onFocus;

  const _ChannelRow({
    super.key,
    required this.label,
    this.hint,
    required this.channels,
    this.cards,
    required this.now,
    required this.width,
    required this.onSelect,
    required this.onFocus,
  });

  @override
  State<_ChannelRow> createState() => _ChannelRowState();
}

class _ChannelRowState extends State<_ChannelRow> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final w = widget.width;
    final h = w * 9 / 16;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 4),
          child: Row(children: [
            Text(widget.label, style: Ui.heading),
            if (widget.hint != null) ...[
              const SizedBox(width: 12),
              Text(widget.hint!, style: Ui.caption),
            ],
          ]),
        ),
        RowFocus(child: SizedBox(
          height: h + 84,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(dragDevices: {
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.trackpad
            }),
            child: ListView.separated(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
              itemCount: widget.channels.length,
              separatorBuilder: (_, __) => const SizedBox(width: 16),
              itemBuilder: (context, i) {
                final ch = widget.channels[i];
                final card = widget.cards?[i];
                final p = card?.airing.programme ?? app.nowOn(ch, widget.now);
                final playing = app.playback.current?.id == ch.id;
                return ShowTile(
                  width: w,
                  title: card?.name ?? p?.title ?? ch.name,
                  sub: p == null ? 'No programme info' : ch.name,
                  channel: ch,
                  programme: p,
                  score: card?.score,
                  progress: p?.progressAt(widget.now),
                  playing: playing,
                  onSelect: () => widget.onSelect(ch),
                  onLongSelect: () => app.toggleFavorite(ch),
                  onFocusChange: (f) {
                    if (!f) return;
                    widget.onFocus(ch);
                    settleRow(this.context); // the row's, not the card's
                  },
                );
              },
            ),
          ),
        )),
      ]),
    );
  }
}
