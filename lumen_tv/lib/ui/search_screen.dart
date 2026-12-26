import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../models.dart';
import '../search.dart';
import '../vod/vod_data.dart';
import 'vod_browse_screen.dart' show openTitle;
import 'vod_widgets.dart';
import '../my_tv.dart';
import 'live_show.dart';
import 'programme_sheet.dart';
import 'tv_widgets.dart';

/// Search channels (name, number, group), and shows and films. A show is one
/// result however it can be watched: its page has the channels it's on and,
/// if it's on demand, the seasons. OK on a channel watches; holding OK
/// favourites it. Escape goes to the guide.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _text = TextEditingController();
  Timer? _debounce;
  List<Channel> _channels = const [];
  List<ProgrammeHit> _programmes = const [];
  List<VodTitle> _titles = const [];
  String _query = '';
  int _token = 0;
  final _field = FocusNode(debugLabel: 'search-field');
  bool _active = false;

  /// When the shell switches to this page, put the cursor in the search box.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.of(context);
    if (active && !_active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && TickerMode.of(context)) _field.requestFocus();
      });
    }
    _active = active;
  }

  @override
  void initState() {
    super.initState();
    _text.addListener(() {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 220), _run);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    _field.dispose();
    super.dispose();
  }

  /// Searches locally on Android/Linux and on the server in the web build.
  Future<void> _run() async {
    if (!mounted) return;
    final q = _text.text;
    final token = ++_token;
    if (q.trim().isEmpty) {
      setState(() {
        _query = q;
        _channels = const [];
        _programmes = const [];
        _titles = const [];
      });
      return;
    }
    final app = AppScope.read(context);
    final vod = app.vod;
    if (vod != null) unawaited(_searchTitles(vod, q, token));
    try {
      final (chans, progs) = await app.search(q);
      if (!mounted || token != _token) return;
      setState(() {
        _query = q;
        _channels = chans;
        _programmes = progs;
      });
    } catch (_) {}
  }

  /// Movies and series, best title matches first, alternating so neither
  /// crowds out the other.
  Future<void> _searchTitles(VodRepo vod, String q, int token) async {
    try {
      final (movies, series) = await vod.search(q);
      if (!mounted || token != _token) return;
      final mixed = <VodTitle>[];
      for (var i = 0; i < movies.length || i < series.length; i++) {
        if (i < movies.length) mixed.add(movies[i]);
        if (i < series.length) mixed.add(series[i]);
      }
      setState(() => _titles = mixed);
    } catch (_) {}
  }

  void _watch(Channel ch) {
    final app = AppScope.read(context);
    final group = app.channelsFor(ch.categoryId);
    final list = group.any((c) => c.id == ch.id) ? group : app.channelsFor(AppState.allId);
    app.tune(ch, list);
    context.push('/watch');
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final now = DateTime.now();
    return KeyedSubtree(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: TvTextField(
              controller: _text,
              focusNode: _field,
              autofocus: true,
              startEditing: true,
              hint: app.vod != null
                  ? 'Search channels, programmes, movies and series'
                  : 'Search channels, numbers, groups and programmes',
              prefixIcon: const Icon(Icons.search),
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => FocusScope.of(context).focusInDirection(TraversalDirection.down),
              style: const TextStyle(fontSize: 22),
            ),
          ),
        ]),
        const SizedBox(height: 18),
        Expanded(
          child: _query.trim().isEmpty
              ? Center(
                  child: Text(
                      app.vod != null
                          ? 'Type a channel, a number like 101, a programme,\na movie or a series. Small typos are fine.'
                          : 'Type a channel name, a number like 101, a group like "sports",\n'
                              'or a programme title. Small typos are fine.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: muted, fontSize: 17)))
              : _results(app, now),
        ),
      ]),
    );
  }

  Widget _results(AppState app, DateTime now) {
    final shows = mergeShows(_query, [for (final h in _programmes) Airing(h.channel, h.programme)],
        _titles, now, app.nonStop);
    final showTiles = [for (final h in shows.take(60)) _showTile(h, now)];
    final label = app.vod != null ? 'Shows & movies' : 'Shows';
    final none = app.guideLoading ? 'Guide still loading…' : 'No matching shows';
    if (isCompact(context)) {
      final channels = [
        _heading('Channels', _channels.length),
        if (_channels.isEmpty) _empty('No matching channels'),
        for (final c in _channels.take(30)) _channelTile(app, c),
        const SizedBox(height: 12),
      ];
      // Whichever was typed goes first.
      final q = showKey(_query);
      final channelFirst = _channels.isNotEmpty &&
          coreName(_channels.first.name).startsWith(q) &&
          !(shows.isNotEmpty && showKey(shows.first.title).startsWith(q));
      return ListView(children: [
        if (channelFirst) ...channels,
        _heading(label, shows.length),
        if (shows.isEmpty) _empty(none),
        ...showTiles,
        const SizedBox(height: 12),
        if (!channelFirst) ...channels,
      ]);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        flex: 3,
        child: FocusTraversalGroup(child: _section(label, shows.length, showTiles, empty: none)),
      ),
      const SizedBox(width: 28),
      Expanded(
        flex: 2,
        child: FocusTraversalGroup(
          child: _section('Channels', _channels.length, [
            for (final c in _channels) _channelTile(app, c),
          ]),
        ),
      ),
    ]);
  }

  /// "On now on 3 channels · Series · 1989".
  Widget _showTile(ShowHit h, DateTime now) {
    final t = h.vod;
    final on = {
      for (final c in [
        for (final a in h.airings)
          if (a.programme.isLiveAt(now)) a.channel,
        ...h.nonStop,
      ])
        c.id: c
    }.values.toList();
    final next = h.airings.where((a) => a.programme.start.isAfter(now)).fold<Airing?>(
        null, (m, a) => m == null || a.programme.start.isBefore(m.programme.start) ? a : m);
    final tv = on.length == 1
        ? 'On now on ${on.first.name}'
        : on.length > 1
            ? 'On now on ${on.length} channels'
            : next != null
                ? '${whenLabel(next.programme, now).split(' – ').first} on ${next.channel.name}'
                : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: FocusTile(
        onSelect: () => t != null ? openTitle(context, t) : openLiveShow(context, h.title),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              width: 44,
              height: 66,
              child: t != null
                  ? Artwork(t.poster, cacheWidth: 100, fallback: const ColoredBox(color: Ui.raised))
                  : ColoredBox(
                      color: Ui.raised,
                      child: Center(
                          child: ChannelLogo((on.firstOrNull ?? next?.channel)?.logo, size: 38))),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(h.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Ui.label.copyWith(fontSize: 17)),
              const SizedBox(height: 3),
              if (tv != null)
                Text(tv,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Ui.caption.copyWith(color: on.isEmpty ? Ui.dim : accent)),
              if (t != null)
                Text(
                    [
                      t.isSeries ? 'Series' : 'Movie',
                      if (t.year != null) t.year!,
                      'On demand',
                    ].join('  ·  '),
                    style: Ui.caption),
            ]),
          ),
          if (on.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(color: Ui.live, borderRadius: BorderRadius.circular(5)),
              child:
                  const Text('LIVE', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
            ),
          if (t?.rating != null) ...[
            const SizedBox(width: 12),
            const Icon(Icons.star_rounded, size: 16, color: Ui.star),
            const SizedBox(width: 3),
            Text(t!.rating!.toStringAsFixed(1), style: Ui.caption.copyWith(color: Ui.dim)),
          ],
        ]),
      ),
    );
  }

  Widget _heading(String title, int count) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(children: [
          Text(title, style: Ui.heading),
          const SizedBox(width: 8),
          Text('$count', style: Ui.caption),
        ]),
      );

  Widget _empty(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(text, style: const TextStyle(color: muted)),
      );

  Widget _section(String title, int count, List<Widget> tiles, {String empty = 'No matches'}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _heading(title, count),
      Expanded(
        child: tiles.isEmpty
            ? Center(child: Text(empty, style: const TextStyle(color: muted)))
            : ListView(children: tiles),
      ),
    ]);
  }

  Widget _channelTile(AppState app, Channel ch) {
    final now = app.nowOn(ch, DateTime.now());
    final fav = app.favorites.contains(ch.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: FocusTile(
        onSelect: () => _watch(ch),
        onLongSelect: () => app.toggleFavorite(ch),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(children: [
          SizedBox(width: 52, child: Text('${ch.number}', style: const TextStyle(color: muted))),
          ChannelLogo(ch.logo, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(ch.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16)),
              Text(
                [app.categoryName(ch.categoryId), if (now != null) now.title]
                    .where((s) => s.isNotEmpty)
                    .join('  ·  '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: muted, fontSize: 13),
              ),
            ]),
          ),
          if (fav) const Icon(Icons.star, size: 18, color: Colors.amber),
        ]),
      ),
    );
  }
}
