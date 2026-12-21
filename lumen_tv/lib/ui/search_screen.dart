import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../models.dart';
import '../search.dart';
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
      });
      return;
    }
    try {
      final (chans, progs) = await AppScope.read(context).search(q);
      if (!mounted || token != _token) return;
      setState(() {
        _query = q;
        _channels = chans;
        _programmes = progs;
      });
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
              hint: 'Search channels, numbers, groups and programmes',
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
              ? const Center(
                  child: Text(
                      'Type a channel name, a number like 101, a group like "sports",\n'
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
                    ]),
        ),
      ]),
    );
  }

  Widget _heading(String title, int count) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text('$title ($count)',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      );

  Widget _empty(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(text, style: const TextStyle(color: muted)),
      );

  Widget _section(String title, int count, List<Widget> tiles, {String empty = 'No matches'}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('$title ($count)', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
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
              decoration:
                  BoxDecoration(color: Colors.redAccent, borderRadius: BorderRadius.circular(4)),
              child:
                  const Text('LIVE', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
            ),
        ]),
      ),
    );
  }
}
