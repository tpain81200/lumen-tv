import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_state.dart';
import '../models.dart';
import '../playback.dart';
import 'group_picker.dart';
import 'shell.dart';
import 'show_picture.dart';
import 'tv_widgets.dart';

/// Channel list page: groups on the left, channels, and the live preview with
/// now/next for the selected channel. Click a channel to play it in the
/// preview, again for full screen (the TV remote's OK plays full screen).
/// Hold OK on a group to pin it, on a channel to favourite it. In the
/// Favourites group, hold OK to move a favourite (Up/Down, then OK) or remove it.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  Channel? _focused;
  List<Programme> _guide = const [];
  Timer? _guideDebounce;
  late final Timer _clock;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    _guideDebounce?.cancel();
    _firstChannel.dispose();
    _movingNode.dispose();
    _channelScroll.dispose();
    super.dispose();
  }

  /// The channel (or group) the remote was last on, and the list's first
  /// channel as a fallback.
  FocusNode? _lastFocus;
  final _firstChannel = FocusNode(debugLabel: 'first-channel');
  final _channelScroll = ScrollController();

  /// From a group: Right or OK goes to the group's first channel, not to
  /// whichever channel happens to sit beside the group on screen.
  void _goToFirstChannel() {
    void focusFirst() {
      if (mounted && _firstChannel.context != null) _firstChannel.requestFocus();
    }

    if (_channelScroll.hasClients && _channelScroll.offset > 0) {
      // Scroll up first; the first channel's tile exists after the next frame.
      _channelScroll.jumpTo(0);
      WidgetsBinding.instance.addPostFrameCallback((_) => focusFirst());
      WidgetsBinding.instance.scheduleFrame();
    } else {
      focusFirst();
    }
  }

  KeyEventResult _onGroupKey(FocusNode node, KeyEvent e) {
    if (e.logicalKey != LogicalKeyboardKey.arrowRight) return KeyEventResult.ignored;
    if (e is KeyDownEvent) _goToFirstChannel();
    return KeyEventResult.handled;
  }

  bool _active = false;

  void _remember() => _lastFocus = FocusManager.instance.primaryFocus;

  /// When the shell switches to this page, put the remote back where it was
  /// (or on the first channel), like the guide and search pages do.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.of(context);
    if (active && !_active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !TickerMode.of(context)) return;
        final last = _lastFocus;
        if (last != null && last.context != null && last.canRequestFocus) {
          last.requestFocus();
        } else if (_firstChannel.context != null) {
          _firstChannel.requestFocus();
        } else {
          FocusScope.of(context).nextFocus();
        }
      });
    }
    _active = active;
  }

  void _onChannelFocused(Channel ch) {
    if (_focused?.id == ch.id) return;
    setState(() {
      _focused = ch;
      _guide = const [];
    });
    _guideDebounce?.cancel();
    _guideDebounce = Timer(const Duration(milliseconds: 350), () async {
      final g = await AppScope.read(context).guideFor(ch);
      if (mounted && _focused?.id == ch.id) setState(() => _guide = g);
    });
  }

  void _play(List<Channel> list, int index) {
    final app = AppScope.read(context);
    final ch = list[index];
    _onChannelFocused(ch);
    if (pointerUi && app.playback.current?.id != ch.id) {
      app.tune(ch, list); // first click: play in the preview
      return;
    }
    app.tune(ch, list);
    context.push('/watch');
  }

  Future<void> _pickGroup() async => ShellScope.of(context)?.pickGroup();

  /// The favourite being moved with the remote (Up/Down moves it, OK finishes).
  String? _moving;
  final _movingNode = FocusNode(debugLabel: 'moving-favourite');

  void _stopMoving() {
    if (_moving != null) setState(() => _moving = null);
  }

  KeyEventResult _onMoveKey(FocusNode node, KeyEvent e) {
    final id = _moving;
    if (id == null || e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final delta = k == LogicalKeyboardKey.arrowUp
        ? -1
        : k == LogicalKeyboardKey.arrowDown
            ? 1
            : 0;
    if (delta == 0) {
      // Left/Right: done moving, and move on as usual.
      if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) _stopMoving();
      return KeyEventResult.ignored;
    }
    if (AppScope.read(context).moveFavorite(id, delta)) {
      // The tile follows the channel to its new place; keep it focused and on screen.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = _movingNode.context;
        if (!mounted || ctx == null) return;
        _movingNode.requestFocus();
        Scrollable.ensureVisible(ctx,
            alignmentPolicy: delta < 0
                ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
                : ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
      });
    }
    return KeyEventResult.handled; // never leave the list while moving
  }

  /// Hold OK on a favourite (in the Favourites group): move or remove it.
  Future<void> _favouriteMenu(Channel ch) async {
    final app = AppScope.read(context);
    final pick = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: surface,
        title: Text(ch.name),
        actions: [
          TvButton(
              label: 'Move',
              icon: Icons.swap_vert,
              autofocus: true,
              onPressed: () => Navigator.pop(context, 'move')),
          TvButton(
              label: 'Remove from favourites',
              icon: Icons.star_border,
              onPressed: () => Navigator.pop(context, 'remove')),
          TvButton(label: 'Cancel', onPressed: () => Navigator.pop(context)),
        ],
      ),
    );
    if (!mounted) return;
    if (pick == 'remove') app.toggleFavorite(ch);
    if (pick == 'move') {
      setState(() => _moving = ch.id);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _movingNode.context != null) _movingNode.requestFocus();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final lib = app.library;
    final compact = isCompact(context);

    Widget body;
    if (lib == null) {
      body = app.loading
          ? const Center(child: CircularProgressIndicator())
          : _ErrorView(message: app.error ?? 'Nothing loaded.', onRetry: app.reload);
    } else {
      body = compact
          // Phones: the playing channel stays visible above the list.
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              ListenableBuilder(
                listenable: app.playback,
                builder: (context, _) => app.playback.current == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _preview(app.playback),
                      ),
              ),
              Expanded(child: FocusTraversalGroup(child: _channelList(app))),
            ])
          : Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SizedBox(width: 270, child: FocusTraversalGroup(child: _categoryList(app))),
              const SizedBox(width: 16),
              Expanded(flex: 5, child: FocusTraversalGroup(child: _channelList(app))),
              const SizedBox(width: 24),
              Expanded(
                flex: 4,
                child: _InfoPanel(
                  channel: _focused,
                  guide: _guide,
                  now: _now,
                  preview: _preview(app.playback),
                ),
              ),
            ]);
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu): () =>
            ShellScope.of(context)?.openMenu(),
      },
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        compact ? _compactHeader(app) : _header(app),
        SizedBox(height: compact ? 8 : 14),
        Expanded(child: body),
      ]),
    );
  }

  /// The shared player, shown at the top of the info panel.
  Widget _preview(Playback pb) => ListenableBuilder(
        listenable: pb,
        builder: (context, _) {
          final ch = pb.current;
          return RepaintBoundary(
            child: HoverBuilder(
              // Phones: only the full-screen button opens it.
              onTap: ch == null || isCompact(context) ? null : () => context.push('/watch'),
              builder: (_) => ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ColoredBox(
                    color: Colors.black,
                    child: Stack(fit: StackFit.expand, children: [
                      if (ch != null) pb.view(),
                      if (ch == null && !pb.buffering)
                        Center(
                          child: Text(
                              pointerUi ? 'Click a channel to watch it here.' : 'Nothing playing',
                              style: const TextStyle(color: muted)),
                        ),
                      if (pb.buffering && pb.error == null)
                        const Center(
                            child: SizedBox(
                                width: 28,
                                height: 28,
                                child: CircularProgressIndicator(strokeWidth: 3, color: accent))),
                      if (pb.notice != null)
                        Positioned(
                          left: 8,
                          right: 8,
                          top: 8,
                          child: Text(pb.notice!,
                              maxLines: 3,
                              style: const TextStyle(
                                  fontSize: 12, backgroundColor: Color(0xCC161B22))),
                        ),
                      if (ch != null)
                        Positioned(
                          left: 10,
                          bottom: 2,
                          right: 2,
                          child: Row(children: [
                            Expanded(
                              child: Text('${ch.number}  ${ch.name}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      shadows: [Shadow(blurRadius: 4)])),
                            ),
                            isCompact(context)
                                ? PointerIconButton(Icons.fullscreen,
                                    tooltip: 'Full screen',
                                    size: 26,
                                    onPressed: () => context.push('/watch'))
                                : const Padding(
                                    padding: EdgeInsets.all(6),
                                    child: Icon(Icons.fullscreen, size: 18, color: muted),
                                  ),
                          ]),
                        ),
                    ]),
                  ),
                ),
              ),
            ),
          );
        },
      );

  /// Phone layout: title, clock and the current group as a button.
  Widget _compactHeader(AppState app) {
    final group = app.categories.where((c) => c.id == app.selectedCategory).firstOrNull?.name ??
        'All channels';
    return Row(children: [
      Expanded(
        child: ActionChip(
          avatar: const Icon(Icons.filter_list, size: 18),
          label: Text(group, maxLines: 1, overflow: TextOverflow.ellipsis),
          onPressed: _pickGroup,
        ),
      ),
      const SizedBox(width: 12),
      Text(hm(_now), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
    ]);
  }

  Widget _header(AppState app) {
    return Row(children: [
      const Text('Live channels', style: Ui.title),
      if ((app.loading && app.library != null) || app.guideLoading) ...[
        const SizedBox(width: 16),
        const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: 8),
        Text(app.guideLoading ? 'Loading guide…' : 'Loading channels…',
            style: const TextStyle(color: muted)),
      ],
      const Spacer(),
      Text(
          pointerUi
              ? 'Click a channel to watch  ·  click again for full screen'
              : 'Hold OK on a group to pin it, on a channel to favourite it  ·  hold Back: tabs',
          style: const TextStyle(color: muted, fontSize: 13)),
    ]);
  }

  Widget _categoryList(AppState app) {
    final cats = app.categories;
    final emptySelection = app.channelsFor(app.selectedCategory).isEmpty;
    return Container(
      decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(14)),
      padding: const EdgeInsets.all(8),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onGroupKey,
        child: ListView.builder(
          itemCount: cats.length,
          itemBuilder: (context, i) {
            final c = cats[i];
            return GroupTile(
              category: c,
              autofocus: c.id == app.selectedCategory && emptySelection,
              focusOnTap: true,
              // Moving onto a group opens it, like most TV guides.
              onFocusChange: (f) {
                if (!f) return;
                _remember();
                app.selectCategory(c.id);
              },
              // A click or tap picks the group; the remote's OK then moves
              // into its channels.
              onSelect: () {
                app.selectCategory(c.id);
                // Only when this group was picked with OK (it has focus). After a
                // click, focus is elsewhere (e.g. the sidebar), and moving it
                // right would land on, and open, a different group.
                final focusedGroup = FocusManager.instance.primaryFocus?.context
                    ?.findAncestorWidgetOfExactType<GroupTile>();
                if (focusedGroup?.category.id == c.id) _goToFirstChannel();
              },
            );
          },
        ),
      ),
    );
  }

  Widget _channelList(AppState app) {
    final list = app.channelsFor(app.selectedCategory);
    if (list.isEmpty) {
      return Center(
        child: Text(
          app.selectedCategory == AppState.favId
              ? 'No favourites yet.\nHold OK on a channel to add it.'
              : 'No channels in this group.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: muted, fontSize: 18),
        ),
      );
    }
    final compact = isCompact(context);
    final inFavs = app.selectedCategory == AppState.favId;
    if (!inFavs && _moving != null) _moving = null;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onMoveKey,
      child: ListView.builder(
        key: PageStorageKey('channels-${app.selectedCategory}'),
        controller: _channelScroll,
        itemCount: list.length,
        itemExtent: 66,
        itemBuilder: (context, i) {
          final ch = list[i];
          final fav = app.favorites.contains(ch.id);
          final now = app.nowOn(ch, _now);
          final moving = _moving == ch.id;
          return Padding(
            key: ValueKey(ch.id),
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: FocusTile(
              autofocus: i == 0 && _moving == null,
              selected: moving,
              focusNode: moving ? _movingNode : (i == 0 ? _firstChannel : null),
              focusOnTap: true,
              onFocusChange: (f) {
                if (!f) {
                  // Focus went somewhere else (Back, the menu): done moving.
                  if (moving) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted && _moving == ch.id && !_movingNode.hasFocus) _stopMoving();
                    });
                  }
                  return;
                }
                _remember();
                _onChannelFocused(ch);
              },
              onSelect: () => _moving != null ? _stopMoving() : _play(list, i),
              onLongSelect: () => _moving != null
                  ? _stopMoving()
                  : inFavs && !pointerUi
                      ? _favouriteMenu(ch)
                      : app.toggleFavorite(ch),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              child: Row(children: [
                SizedBox(
                  width: compact ? 42 : 52,
                  child: Text('${ch.number}', style: const TextStyle(color: muted, fontSize: 15)),
                ),
                ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: SizedBox(
                    width: 85,
                    height: 48,
                    child: ShowPicture(
                        channel: ch,
                        programme: now,
                        cacheWidth: 240,
                        fallback: LogoBackdrop(ch, size: 40)),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(ch.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 17)),
                      if (now != null)
                        Text(now.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, color: muted)),
                    ],
                  ),
                ),
                if (moving)
                  const Padding(
                    padding: EdgeInsets.only(left: 8),
                    child: Text('↑ ↓ move · OK done', style: TextStyle(color: muted, fontSize: 13)),
                  ),
                if (pointerUi && inFavs) ...[
                  PointerIconButton(Icons.arrow_upward,
                      tooltip: 'Move up',
                      size: 18,
                      color: muted,
                      onPressed: i == 0 ? null : () => app.moveFavorite(ch.id, -1)),
                  PointerIconButton(Icons.arrow_downward,
                      tooltip: 'Move down',
                      size: 18,
                      color: muted,
                      onPressed: i == list.length - 1 ? null : () => app.moveFavorite(ch.id, 1)),
                ],
                if (pointerUi)
                  PointerIconButton(fav ? Icons.star : Icons.star_border,
                      tooltip: fav ? 'Remove from favourites' : 'Add to favourites',
                      color: fav ? Colors.amber : muted,
                      size: 20,
                      onPressed: () => app.toggleFavorite(ch))
                else if (fav)
                  const Icon(Icons.star, size: 18, color: Colors.amber),
              ]),
            ),
          );
        },
      ),
    );
  }
}

class _InfoPanel extends StatelessWidget {
  final Channel? channel;
  final List<Programme> guide;
  final DateTime now;
  final Widget? preview;

  const _InfoPanel({required this.channel, required this.guide, required this.now, this.preview});

  @override
  Widget build(BuildContext context) {
    final ch = channel;
    if (ch == null) {
      return Align(alignment: Alignment.topCenter, child: preview ?? const SizedBox.shrink());
    }
    final current = guide.where((p) => p.isLiveAt(now)).firstOrNull;
    final upcoming = guide.where((p) => p.start.isAfter(now)).take(4).toList();

    return Container(
      decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(14)),
      padding: const EdgeInsets.all(20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (preview != null) ...[preview!, const SizedBox(height: 16)],
        Expanded(
            child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 142,
                height: 80,
                child: ShowPicture(
                    channel: ch,
                    programme: current,
                    cacheWidth: 400,
                    fallback: LogoBackdrop(ch, size: 64)),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(ch.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                Text('Channel ${ch.number}', style: const TextStyle(color: muted)),
              ]),
            ),
          ]),
          const SizedBox(height: 20),
          if (current == null && upcoming.isEmpty)
            const Text('No programme guide for this channel.', style: TextStyle(color: muted))
          else ...[
            if (current != null) ...[
              const Text('NOW',
                  style: TextStyle(color: accent, fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 4),
              Text(current.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Row(children: [
                Text(hm(current.start), style: const TextStyle(color: muted)),
                const SizedBox(width: 10),
                Expanded(
                  child: LinearProgressIndicator(
                    value: current.progressAt(now),
                    minHeight: 4,
                    borderRadius: BorderRadius.circular(2),
                    color: accent,
                    backgroundColor: const Color(0x22FFFFFF),
                  ),
                ),
                const SizedBox(width: 10),
                Text(hm(current.end), style: const TextStyle(color: muted)),
              ]),
              if (current.description.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(current.description,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xFFC9D1D9), height: 1.35)),
              ],
              const SizedBox(height: 18),
            ],
            if (upcoming.isNotEmpty) ...[
              const Text('NEXT',
                  style: TextStyle(color: muted, fontWeight: FontWeight.w700, fontSize: 13)),
              const SizedBox(height: 6),
              for (final p in upcoming)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(children: [
                    SizedBox(
                        width: 56, child: Text(hm(p.start), style: const TextStyle(color: muted))),
                    Expanded(child: Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  ]),
                ),
            ],
          ],
          const SizedBox(height: 16),
          Text(
              AppScope.of(context).selectedCategory == AppState.favId
                  ? 'OK: watch   ·   Hold OK: move or remove   ·   Guide button: full TV guide'
                  : 'OK: watch   ·   Hold OK: favourite   ·   Guide button: full TV guide',
              style: const TextStyle(color: muted, fontSize: 13)),
        ]))),
      ]),
    );
  }
}

class _ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _ErrorView({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.error_outline, size: 48, color: Ui.live),
        const SizedBox(height: 12),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Text(message, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18)),
        ),
        const SizedBox(height: 20),
        Row(mainAxisSize: MainAxisSize.min, children: [
          TvButton(
              label: 'Retry',
              icon: Icons.refresh,
              onPressed: onRetry,
              autofocus: true,
              primary: true),
        ]),
      ]),
    );
  }
}
