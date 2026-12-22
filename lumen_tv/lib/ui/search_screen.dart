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
import 'shell.dart';
import 'tv_widgets.dart';

/// Search channels (name, number, group) and programmes in the guide.
/// OK watches; holding OK on a channel favourites it. Escape goes to the guide.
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

  String _when(Programme p, DateTime now) {
    if (p.isLiveAt(now)) return 'Now · until ${hm(p.end)}';
    final today = DateTime(now.year, now.month, now.day);
    final d = DateTime(p.start.year, p.start.month, p.start.day);
    final day = d == today
        ? 'Today'
        : (d.difference(today).inDays == 1 ? 'Tomorrow' : '${p.start.day}/${p.start.month}');
    return '$day ${hm(p.start)} – ${hm(p.end)}';
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final now = DateTime.now();
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () => ShellScope.of(context)?.back(),
      },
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
              : isCompact(context)
                  // Phones: one list, channels first.
                  ? ListView(children: [
                      _heading('Channels', _channels.length),
                      if (_channels.isEmpty) _empty('No matching channels'),
                      for (final c in _channels.take(30)) _channelTile(app, c),
                      const SizedBox(height: 12),
                      _heading('Programmes', _programmes.length),
                      if (_programmes.isEmpty)
                        _empty(
                            app.guideLoading ? 'Guide still loading…' : 'No matching programmes'),
                      for (final h in _programmes) _programmeTile(h, now),
                      if (app.vod != null) ...[
                        const SizedBox(height: 12),
                        _heading('Movies & series', _titles.length),
                        if (_titles.isEmpty) _empty('No matching movies or series'),
                        for (final t in _titles) _titleTile(t),
                      ],
                    ])
                  : Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Expanded(
                        child: FocusTraversalGroup(
                          child: _section('Channels', _channels.length, [
                            for (final c in _channels) _channelTile(app, c),
                          ]),
                        ),
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        child: FocusTraversalGroup(
                          child: _section(
                              'Programmes',
                              _programmes.length,
                              [
                                for (final h in _programmes) _programmeTile(h, now),
                              ],
                              empty: app.guideLoading
                                  ? 'Guide still loading…'
                                  : 'No matching programmes'),
                        ),
                      ),
                      if (app.vod != null) ...[
                        const SizedBox(width: 24),
                        Expanded(
                          child: FocusTraversalGroup(
                            child: _section('Movies & series', _titles.length,
                                [for (final t in _titles) _titleTile(t)],
                                empty: 'No matching movies or series'),
                          ),
                        ),
                      ],
                    ]),
        ),
      ]),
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

  Widget _titleTile(VodTitle t) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: FocusTile(
          onSelect: () => openTitle(context, t),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 36,
                height: 54,
                child:
                    Artwork(t.poster, cacheWidth: 80, fallback: const ColoredBox(color: Ui.raised)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16)),
                const SizedBox(height: 2),
                Text([t.isSeries ? 'Series' : 'Movie', if (t.year != null) t.year!].join('  ·  '),
                    style: Ui.caption),
              ]),
            ),
            if (t.rating != null) ...[
              const Icon(Icons.star_rounded, size: 16, color: Ui.star),
              const SizedBox(width: 3),
              Text(t.rating!.toStringAsFixed(1), style: Ui.caption.copyWith(color: Ui.dim)),
            ],
          ]),
        ),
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

  Widget _programmeTile(ProgrammeHit h, DateTime now) {
    final live = h.programme.isLiveAt(now);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: FocusTile(
        onSelect: () => _watch(h.channel),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(children: [
          ChannelLogo(h.channel.logo, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(h.programme.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 16)),
              Text('${_when(h.programme, now)}  ·  ${h.channel.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: live ? accent : muted, fontSize: 13)),
            ]),
          ),
          if (live)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(color: Ui.live, borderRadius: BorderRadius.circular(5)),
              child:
                  const Text('LIVE', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
            ),
        ]),
      ),
    );
  }
}
