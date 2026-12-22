import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../server_api.dart' show NeedsLogin;
import '../sources/net.dart';
import '../vod/vod_data.dart';
import 'tv_widgets.dart';
import 'vod_widgets.dart';

/// Opens a title's page.
void openTitle(BuildContext context, VodTitle t) =>
    context.push('/${t.isSeries ? 'show' : 'movie'}/${t.id}', extra: t);

/// Movies or Series: a large preview of whatever is focused, then rows —
/// Continue watching, Popular, Recently added, and one per group.
class VodBrowseScreen extends StatefulWidget {
  final VodKind kind;
  const VodBrowseScreen({super.key, required this.kind});

  @override
  State<VodBrowseScreen> createState() => _VodBrowseScreenState();
}

class _VodBrowseScreenState extends State<VodBrowseScreen> {
  VodHome? _home;
  String? _error;
  bool _loading = false;
  String? _loadedFor;
  int _seenWatched = -1;
  final _hero = ValueNotifier<VodTitle?>(null);
  final _heroDetails = ValueNotifier<VodDetails?>(null);
  final Map<String, VodDetails> _details = {};
  final _debounce = Debouncer(const Duration(milliseconds: 450));
  final _first = FocusNode(debugLabel: 'vod-first');
  FocusNode? _lastFocus;
  bool _active = false;

  bool get _movies => widget.kind == VodKind.movie;
  String get _noun => _movies ? 'movies' : 'series';

  ValueNotifier<int>? _watched;

  /// Something was watched: refresh Continue watching (now, or when shown).
  void _onWatched() {
    if (!mounted || _home == null || _loadedFor == null) return;
    if (TickerMode.of(context)) _load(_loadedFor!, quiet: true);
  }

  @override
  void dispose() {
    _watched?.removeListener(_onWatched);
    _hero.dispose();
    _heroDetails.dispose();
    _debounce.cancel();
    _first.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    if (_watched == null) _watched = app.vodWatched..addListener(_onWatched);
    final active = TickerMode.of(context);
    final key = '${app.serviceId}|${app.direct}';
    if (active && (_loadedFor != key || _home == null && !_loading && _error == null)) {
      _load(key);
    } else if (active && app.vodWatched.value != _seenWatched && _home != null) {
      _load(key, quiet: true);
    }
    if (active && !_active) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _restoreFocus());
    }
    if (!active && _active) _lastFocus = FocusManager.instance.primaryFocus;
    _active = active;
  }

  void _restoreFocus() {
    if (!mounted || !TickerMode.of(context)) return;
    final last = _lastFocus;
    if (last != null && last.context != null && last.canRequestFocus) {
      last.requestFocus();
    } else if (_first.context != null) {
      _first.requestFocus();
    }
  }

  Future<void> _load(String key, {bool quiet = false}) async {
    final app = AppScope.read(context);
    final repo = app.vod;
    if (repo == null) return; // the server's status isn't in yet, or no movies
    _loadedFor = key;
    _seenWatched = app.vodWatched.value;
    if (!quiet) {
      setState(() {
        _loading = true;
        _error = null;
        _home = null;
        _details.clear();
        _hero.value = null;
      });
    }
    try {
      final h = await repo.home(widget.kind);
      if (!mounted || _loadedFor != key) return;
      setState(() => _home = h);
      if (!quiet) {
        _hero.value = h.continuing.firstOrNull ?? h.popular.firstOrNull ?? h.recent.firstOrNull;
        _loadHeroDetails();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && TickerMode.of(context) && _first.context != null) _first.requestFocus();
        });
      }
    } on NeedsLogin {
      app.signedIn = false;
      app.notifyListeners();
    } catch (e) {
      if (mounted && !quiet) setState(() => _error = describeError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _focused(VodTitle t) {
    if (_hero.value?.id == t.id && _hero.value?.kind == t.kind) return;
    _hero.value = t;
    _heroDetails.value = _details['${t.kind.name}:${t.id}'];
    _debounce.run(_loadHeroDetails);
  }

  /// Movies lists have no plot or wide picture; fetch them for the preview.
  Future<void> _loadHeroDetails() async {
    final t = _hero.value;
    final repo = AppScope.read(context).vod;
    if (t == null || repo == null || t.isSeries) return;
    final key = '${t.kind.name}:${t.id}';
    final hit = _details[key];
    if (hit != null) {
      _heroDetails.value = hit;
      return;
    }
    try {
      final d = await repo.details(t);
      _details[key] = d;
      if (mounted && _hero.value?.id == t.id) _heroDetails.value = d;
    } catch (_) {}
  }

  Future<void> _continueMenu(VodTitle t) async {
    final repo = AppScope.read(context).vod;
    final pick = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(t.title),
        content: const Text('Remove it from Continue watching? Where you left off is forgotten.',
            style: Ui.body),
        actions: [
          TvButton(
              label: 'Remove',
              icon: Icons.close_rounded,
              autofocus: true,
              onPressed: () => Navigator.pop(c, true)),
          TvButton(label: 'Cancel', onPressed: () => Navigator.pop(c, false)),
        ],
      ),
    );
    if (pick == true && repo != null && mounted) {
      await repo.forget(t);
      if (mounted) _load(_loadedFor!, quiet: true);
    }
  }

  void _seeAll(String? group, String name) =>
      context.push('/browse/${widget.kind.name}/${group ?? 'all'}', extra: name);

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final compact = isCompact(context);
    if (app.vod == null) {
      if (app.loading || app.library == null) {
        return _Message(title: 'Loading…', text: 'Getting the channel list first.', busy: true);
      }
      return _Message(
        icon: Icons.movie_filter_outlined,
        title: 'No ${_noun} on this service',
        text:
            'Movies and series come with Xtream Codes logins. Choose another service from the menu.',
      );
    }
    final home = _home;
    if (home == null) {
      if (_error != null) {
        return _Message(
          icon: Icons.cloud_off_rounded,
          title: 'Couldn\'t load $_noun',
          text: _error!,
          action: TvButton(
              label: 'Try again',
              icon: Icons.refresh_rounded,
              autofocus: true,
              onPressed: () => _load('${app.serviceId}|${app.direct}')),
        );
      }
      return _Message(
        title: 'Getting the $_noun list…',
        text: 'The first time can take up to a minute: there are a lot of them.',
        busy: true,
      );
    }
    final w = compact ? 108.0 : 136.0;
    final rows = <Widget>[
      if (home.continuing.isNotEmpty)
        PosterRow(
          key: const ValueKey('continue'),
          label: 'Continue watching',
          items: home.continuing,
          posterWidth: w,
          firstNode: _first,
          onSelect: (t) => openTitle(context, t),
          onLongSelect: _continueMenu,
          onFocus: _focused,
        ),
      if (home.popular.isNotEmpty)
        PosterRow(
          key: const ValueKey('popular'),
          label: 'Popular',
          items: home.popular,
          posterWidth: w,
          firstNode: home.continuing.isEmpty ? _first : null,
          onSelect: (t) => openTitle(context, t),
          onFocus: _focused,
        ),
      PosterRow(
        key: const ValueKey('recent'),
        label: 'Recently added',
        items: home.recent,
        posterWidth: w,
        firstNode: home.continuing.isEmpty && home.popular.isEmpty ? _first : null,
        onSelect: (t) => openTitle(context, t),
        onFocus: _focused,
        onSeeAll: home.total > home.recent.length ? () => _seeAll(null, 'All $_noun') : null,
      ),
      for (final g in home.groups)
        PosterRow(
          key: ValueKey('g${g.id}'),
          label: g.name,
          load: (o, l) => app.vod!.list(widget.kind, g.id, o, l),
          posterWidth: w,
          onSelect: (t) => openTitle(context, t),
          onFocus: _focused,
          onSeeAll: () => _seeAll(g.id, g.name),
        ),
    ];
    // Rows leave room for a focused poster's glow, so the list itself can
    // clip: nothing scrolled away is drawn over the preview above it.
    final list = ListView(
      padding: EdgeInsets.fromLTRB(0, compact ? 8 : 4, 0, 40),
      children: rows,
    );
    if (compact) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Text(_movies ? 'Movies' : 'Series', style: Ui.title),
        ),
        Expanded(child: list),
      ]);
    }
    return LayoutBuilder(builder: (context, c) {
      final heroH = (c.maxHeight * 0.44).clamp(220.0, 420.0);
      return Stack(children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: heroH + 80,
          child: _HeroBackdrop(hero: _hero, details: _heroDetails),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
              height: heroH, child: _HeroText(hero: _hero, details: _heroDetails, movies: _movies)),
          Expanded(
              child: ShaderMask(
            shaderCallback: (r) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x00FFFFFF), Color(0xFFFFFFFF)],
              stops: [0, 0.06],
            ).createShader(r),
            blendMode: BlendMode.dstIn,
            child: list,
          )),
        ]),
      ]);
    });
  }
}

/// The preview's picture: the title's wide artwork faded into the page.
class _HeroBackdrop extends StatelessWidget {
  final ValueNotifier<VodTitle?> hero;
  final ValueNotifier<VodDetails?> details;
  const _HeroBackdrop({required this.hero, required this.details});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([hero, details]),
        builder: (context, _) {
          final t = hero.value;
          final d = details.value?.title.id == t?.id ? details.value : null;
          final url = d?.backdrop ?? t?.backdrop;
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 420),
            child: KeyedSubtree(
              key: ValueKey(url ?? t?.poster ?? 'none'),
              child: Stack(fit: StackFit.expand, children: [
                if (url != null)
                  Align(
                    alignment: Alignment.topRight,
                    child: FractionallySizedBox(
                      widthFactor: 0.74,
                      child: Feathered(
                        child: Artwork(url,
                            alignment: Alignment.topCenter,
                            cacheWidth: 1280,
                            fallback: const SizedBox()),
                      ),
                    ),
                  )
                else if (t?.poster != null)
                  Align(
                    alignment: Alignment.topRight,
                    child: FractionallySizedBox(
                      widthFactor: 0.6,
                      child: Opacity(
                        opacity: 0.45,
                        child: ImageFiltered(
                          imageFilter:
                              ColorFilter.mode(Ui.bg.withValues(alpha: 0.2), BlendMode.darken),
                          child: Artwork(t!.poster, cacheWidth: 160, fallback: const SizedBox()),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
          );
        },
      );
}

class _HeroText extends StatelessWidget {
  final ValueNotifier<VodTitle?> hero;
  final ValueNotifier<VodDetails?> details;
  final bool movies;
  const _HeroText({required this.hero, required this.details, required this.movies});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([hero, details]),
        builder: (context, _) {
          final t = hero.value;
          if (t == null) return const SizedBox.shrink();
          final d = details.value?.title.id == t.id ? details.value : null;
          final plot = d?.plot.isNotEmpty == true ? d!.plot : (t.plot ?? '');
          final genre = d?.genre.isNotEmpty == true ? d!.genre : (t.genre ?? '');
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 240),
            switchInCurve: Ui.ease,
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.bottomLeft,
              children: [...previous, if (current != null) current],
            ),
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(
                  position: Tween(begin: const Offset(0, 0.03), end: Offset.zero).animate(a),
                  child: child),
            ),
            child: Padding(
              key: ValueKey('${t.kind.name}${t.id}'),
              padding: const EdgeInsets.fromLTRB(12, 28, 0, 20),
              child: SizedBox(
                width: 620,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Row(children: [
                      Tag(movies ? 'MOVIE' : 'SERIES'),
                      if (t.season != null) ...[
                        const SizedBox(width: 8),
                        Tag(t.season! > 0 ? 'S${t.season} E${t.episode}' : 'SPECIAL',
                            color: Ui.text),
                      ],
                    ]),
                    const SizedBox(height: 12),
                    Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: Ui.display),
                    const SizedBox(height: 12),
                    MetaLine(
                      rating: t.rating,
                      parts: [
                        t.year ?? '',
                        genre.split(',').take(2).join(', '),
                        runtime(d?.duration ?? 0)
                      ],
                    ),
                    if (plot.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(plot, maxLines: 3, overflow: TextOverflow.ellipsis, style: Ui.body),
                    ],
                    if (t.progress != null) ...[
                      const SizedBox(height: 14),
                      SizedBox(width: 240, child: ProgressLine(t.progress!)),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      );
}

class _Message extends StatelessWidget {
  final IconData? icon;
  final String title;
  final String text;
  final Widget? action;
  final bool busy;
  const _Message(
      {this.icon, required this.title, required this.text, this.action, this.busy = false});

  @override
  Widget build(BuildContext context) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (busy)
              const SizedBox(
                  width: 36, height: 36, child: CircularProgressIndicator(strokeWidth: 3))
            else if (icon != null)
              Icon(icon, size: 48, color: Ui.faint),
            const SizedBox(height: 18),
            Text(title, style: Ui.title, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(text, style: Ui.body, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 22), action!],
          ]),
        ),
      );
}

/// Every title in one group (or all of them), as a grid.
class VodGroupScreen extends StatefulWidget {
  final VodKind kind;
  final String? group;
  final String name;
  const VodGroupScreen({super.key, required this.kind, this.group, required this.name});

  @override
  State<VodGroupScreen> createState() => _VodGroupScreenState();
}

class _VodGroupScreenState extends State<VodGroupScreen> {
  final List<VodTitle> _items = [];
  int _total = -1;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _more());
  }

  Future<void> _more() async {
    final repo = AppScope.read(context).vod;
    if (_busy || repo == null || (_total >= 0 && _items.length >= _total)) return;
    _busy = true;
    try {
      final (total, items) = await repo.list(widget.kind, widget.group, _items.length, 60);
      if (!mounted) return;
      setState(() {
        _total = total;
        _items.addAll(items);
      });
    } catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact = isCompact(context);
    final w = compact ? 104.0 : 140.0;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: screenPadding(context),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              if (pointerUi)
                PointerIconButton(Icons.arrow_back_rounded,
                    tooltip: 'Back',
                    onPressed: () => context.canPop() ? context.pop() : context.go('/')),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 0, 4),
                child: Text(widget.name, style: Ui.title),
              ),
              const SizedBox(width: 12),
              if (_total >= 0)
                Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('$_total', style: Ui.caption)),
            ]),
            const SizedBox(height: 8),
            Expanded(
              child: _error != null && _items.isEmpty
                  ? Center(child: Text(_error!, style: Ui.body))
                  : _total < 0
                      ? const Center(child: CircularProgressIndicator())
                      : NotificationListener<ScrollNotification>(
                          onNotification: (n) {
                            if (n.metrics.pixels > n.metrics.maxScrollExtent - 800) _more();
                            return false;
                          },
                          child: GridView.builder(
                            clipBehavior: Clip.none,
                            padding: const EdgeInsets.fromLTRB(8, 16, 8, 40),
                            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: w + 24,
                              mainAxisSpacing: 22,
                              crossAxisSpacing: 18,
                              childAspectRatio: w / (w * 1.5 + 46),
                            ),
                            itemCount: _items.length,
                            itemBuilder: (context, i) {
                              final t = _items[i];
                              return Align(
                                alignment: Alignment.topCenter,
                                child: PosterCard(t,
                                    width: w,
                                    showTitle: true,
                                    onSelect: () => openTitle(context, t),
                                    onFocusChange: (f) {
                                      if (f && i > _items.length - 18) _more();
                                    },
                                    focusNode: null),
                              );
                            },
                          ),
                        ),
            ),
          ]),
        ),
      ),
    );
  }
}
