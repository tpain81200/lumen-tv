import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../server_api.dart';
import '../vod/vod_data.dart';
import 'tv_widgets.dart';

/// The session cookie goes only to our own server, never to a provider.
Map<String, String>? imageHeaders(String url) =>
    !kIsWeb && url.startsWith(ServerApi.base.toString()) ? ServerApi.headers : null;

/// A network picture that fades in, with a quiet placeholder.
class Artwork extends StatelessWidget {
  final String? url;
  final BoxFit fit;
  final Alignment alignment;
  final int? cacheWidth;
  final Widget? fallback;

  const Artwork(this.url,
      {super.key,
      this.fit = BoxFit.cover,
      this.alignment = Alignment.center,
      this.cacheWidth,
      this.fallback});

  @override
  Widget build(BuildContext context) {
    final u = url;
    final empty = fallback ?? const ColoredBox(color: Ui.surface);
    if (u == null) return empty;
    return Image.network(
      u,
      headers: imageHeaders(u),
      fit: fit,
      alignment: alignment,
      cacheWidth: cacheWidth,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, __, ___) => empty,
      frameBuilder: (context, child, frame, sync) => sync
          ? child
          : Stack(fit: StackFit.passthrough, children: [
              empty,
              AnimatedOpacity(
                opacity: frame == null ? 0 : 1,
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOut,
                child: child,
              ),
            ]),
    );
  }
}

/// A title's poster when there is no artwork: its name on a soft gradient.
class PosterFallback extends StatelessWidget {
  final String title;
  const PosterFallback(this.title, {super.key});

  @override
  Widget build(BuildContext context) {
    final h = (title.hashCode % 360).abs().toDouble();
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            HSLColor.fromAHSL(1, h, 0.35, 0.22).toColor(),
            HSLColor.fromAHSL(1, (h + 40) % 360, 0.4, 0.10).toColor(),
          ],
        ),
      ),
      padding: const EdgeInsets.all(12),
      alignment: Alignment.bottomLeft,
      child: Text(title,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, height: 1.15)),
    );
  }
}

/// A thin watched-so-far bar.
class ProgressLine extends StatelessWidget {
  final double value;
  final double height;
  const ProgressLine(this.value, {super.key, this.height = 4});

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(height),
        child: SizedBox(
          height: height,
          child: Stack(fit: StackFit.expand, children: [
            const ColoredBox(color: Color(0x40FFFFFF)),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: value.clamp(0.0, 1.0),
              child: const ColoredBox(color: Ui.accent),
            ),
          ]),
        ),
      );
}

/// A remote/mouse/touch focusable card that lifts and glows when focused.
class LiftCard extends StatefulWidget {
  final Widget child;
  final double width;
  final double height;
  final double radius;
  final VoidCallback? onSelect;
  final VoidCallback? onLongSelect;
  final ValueChanged<bool>? onFocusChange;
  final FocusNode? focusNode;
  final bool autofocus;
  final double lift;

  const LiftCard({
    super.key,
    required this.child,
    required this.width,
    required this.height,
    this.radius = Ui.rMd,
    this.onSelect,
    this.onLongSelect,
    this.onFocusChange,
    this.focusNode,
    this.autofocus = false,
    this.lift = 1.07,
  });

  @override
  State<LiftCard> createState() => _LiftCardState();
}

class _LiftCardState extends State<LiftCard> {
  bool _focused = false;
  bool _hovered = false;
  DateTime? _downAt;
  bool _longFired = false;

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (!isOkKey(e.logicalKey)) return KeyEventResult.ignored;
    if (e is KeyDownEvent) {
      _downAt = DateTime.now();
      _longFired = false;
    } else if (e is KeyRepeatEvent) {
      final d = _downAt;
      if (!_longFired &&
          widget.onLongSelect != null &&
          d != null &&
          DateTime.now().difference(d) > const Duration(milliseconds: 600)) {
        _longFired = true;
        widget.onLongSelect!();
      }
    } else if (e is KeyUpEvent) {
      if (_downAt != null && !_longFired) widget.onSelect?.call();
      _downAt = null;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final lit = _focused || _hovered;
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      onFocusChange: (f) {
        setState(() => _focused = f);
        widget.onFocusChange?.call(f);
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onSelect,
          onLongPress: widget.onLongSelect,
          child: AnimatedScale(
            scale: lit ? widget.lift : 1,
            duration: Ui.medium,
            curve: Ui.ease,
            child: AnimatedContainer(
              duration: Ui.medium,
              curve: Ui.ease,
              width: widget.width,
              height: widget.height,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(widget.radius),
                boxShadow: [
                  if (_focused) ...[
                    BoxShadow(
                        color: Ui.accent.withValues(alpha: 0.35), blurRadius: 26, spreadRadius: 1),
                    const BoxShadow(
                        color: Color(0x99000000), blurRadius: 24, offset: Offset(0, 12)),
                  ] else
                    const BoxShadow(color: Color(0x66000000), blurRadius: 12, offset: Offset(0, 6)),
                ],
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(widget.radius),
                border: Border.all(
                  color: _focused ? Ui.text.withValues(alpha: 0.92) : Ui.line,
                  width: _focused ? 2.5 : 1,
                ),
              ),
              child: ClipRRect(
                  borderRadius: BorderRadius.circular(widget.radius), child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}

/// A poster: artwork, a watched-so-far bar, and (series) the episode.
class PosterCard extends StatelessWidget {
  final VodTitle title;
  final double width;
  final VoidCallback? onSelect;
  final VoidCallback? onLongSelect;
  final ValueChanged<bool>? onFocusChange;
  final FocusNode? focusNode;
  final bool showTitle;

  const PosterCard(
    this.title, {
    super.key,
    this.width = 136,
    this.onSelect,
    this.onLongSelect,
    this.onFocusChange,
    this.focusNode,
    this.showTitle = false,
  });

  @override
  Widget build(BuildContext context) {
    final h = width * 1.5;
    final p = title.progress;
    final card = LiftCard(
      width: width,
      height: h,
      focusNode: focusNode,
      onSelect: onSelect,
      onLongSelect: onLongSelect,
      onFocusChange: onFocusChange,
      child: Stack(fit: StackFit.expand, children: [
        Artwork(title.poster,
            cacheWidth: (width * 2).round(), fallback: PosterFallback(title.title)),
        if (p != null || title.season != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(8, 18, 8, 8),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x00000000), Color(0xD9000000)],
                ),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (title.season != null)
                  Text(
                      title.season! > 0
                          ? 'S${title.season} E${title.episode}'
                          : 'Special ${title.episode}',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                if (p != null) ...[const SizedBox(height: 5), ProgressLine(p, height: 3)],
              ]),
            ),
          ),
      ]),
    );
    if (!showTitle) return card;
    return SizedBox(
      width: width,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        card,
        const SizedBox(height: 8),
        Text(title.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Ui.label),
        if (title.year != null) Text(title.year!, style: Ui.caption),
      ]),
    );
  }
}

/// ★ 7.9 · 2021 · Drama · 1h 46m
class MetaLine extends StatelessWidget {
  final double? rating;
  final List<String> parts;
  final double size;
  const MetaLine({super.key, this.rating, this.parts = const [], this.size = 15});

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[
      if (rating != null)
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.star_rounded, size: size + 3, color: Ui.star),
          const SizedBox(width: 3),
          Text(rating!.toStringAsFixed(1),
              style: TextStyle(fontSize: size, fontWeight: FontWeight.w700, color: Ui.text)),
        ]),
      for (final p in parts.where((p) => p.trim().isNotEmpty))
        Text(p, style: TextStyle(fontSize: size, color: Ui.dim, fontWeight: FontWeight.w500)),
    ];
    final out = <Widget>[];
    for (final (i, w) in items.indexed) {
      if (i > 0) {
        out.add(Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Container(
              width: 4,
              height: 4,
              decoration: const BoxDecoration(color: Ui.faint, shape: BoxShape.circle)),
        ));
      }
      out.add(w);
    }
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 6, children: out);
  }
}

/// A labelled horizontal row of posters that loads as it comes into view.
class PosterRow extends StatefulWidget {
  final String label;
  final List<VodTitle>? items;
  final Future<(int, List<VodTitle>)> Function(int offset, int limit)? load;
  final void Function(VodTitle) onSelect;
  final void Function(VodTitle)? onLongSelect;
  final void Function(VodTitle) onFocus;
  final VoidCallback? onSeeAll;
  final double posterWidth;
  final FocusNode? firstNode;

  const PosterRow({
    super.key,
    required this.label,
    this.items,
    this.load,
    required this.onSelect,
    this.onLongSelect,
    required this.onFocus,
    this.onSeeAll,
    this.posterWidth = 136,
    this.firstNode,
  });

  @override
  State<PosterRow> createState() => _PosterRowState();
}

class _PosterRowState extends State<PosterRow> with AutomaticKeepAliveClientMixin {
  List<VodTitle>? _items;
  int _total = 0;
  bool _failed = false;
  final _scroll = ScrollController();

  static const pageSize = 30;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _items = widget.items;
    _total = widget.items?.length ?? 0;
    if (_items == null) _fetch();
  }

  @override
  void didUpdateWidget(PosterRow old) {
    super.didUpdateWidget(old);
    if (widget.items != null && widget.items != old.items) {
      _items = widget.items;
      _total = widget.items!.length;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    try {
      final (total, items) = await widget.load!(0, pageSize);
      if (mounted) {
        setState(() {
          _items = items;
          _total = total;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _nudge(double by) =>
      _scroll.animateTo((_scroll.offset + by).clamp(0, _scroll.position.maxScrollExtent),
          duration: Ui.medium, curve: Ui.ease);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final items = _items;
    if (_failed || (items != null && items.isEmpty)) return const SizedBox.shrink();
    final w = widget.posterWidth;
    final h = w * 1.5;
    final more = widget.onSeeAll != null && _total > (items?.length ?? 0);
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 4),
          child: Row(children: [
            Text(widget.label, style: Ui.heading),
            if (_total > 0 && widget.load != null) ...[
              const SizedBox(width: 10),
              Text('$_total', style: Ui.caption),
            ],
            const Spacer(),
            if (pointerUi && items != null) ...[
              PointerIconButton(Icons.chevron_left_rounded,
                  tooltip: 'Scroll left', onPressed: () => _nudge(-(w + 16) * 4)),
              PointerIconButton(Icons.chevron_right_rounded,
                  tooltip: 'Scroll right', onPressed: () => _nudge((w + 16) * 4)),
            ],
          ]),
        ),
        RowFocus(child: SizedBox(
          // Room for the focused card to grow and glow without clipping.
          height: h + 28,
          child: items == null
              ? ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                  itemCount: 8,
                  separatorBuilder: (_, __) => const SizedBox(width: 16),
                  itemBuilder: (_, __) => _Skeleton(width: w, height: h),
                )
              : ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(dragDevices: {
                    PointerDeviceKind.touch,
                    PointerDeviceKind.mouse,
                    PointerDeviceKind.trackpad
                  }),
                  child: ListView.separated(
                    controller: _scroll,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                    itemCount: items.length + (more ? 1 : 0),
                    separatorBuilder: (_, __) => const SizedBox(width: 16),
                    itemBuilder: (context, i) {
                      if (i == items.length) {
                        return _SeeAll(
                            width: w,
                            height: h,
                            total: _total,
                            onSelect: widget.onSeeAll!,
                            onFocus: () => settleRow(this.context));
                      }
                      final t = items[i];
                      return PosterCard(
                        t,
                        width: w,
                        focusNode: i == 0 ? widget.firstNode : null,
                        onSelect: () => widget.onSelect(t),
                        onLongSelect:
                            widget.onLongSelect == null ? null : () => widget.onLongSelect!(t),
                        onFocusChange: (f) {
                          if (!f) return;
                          widget.onFocus(t);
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

class _SeeAll extends StatelessWidget {
  final double width, height;
  final int total;
  final VoidCallback onSelect;
  final VoidCallback onFocus;
  const _SeeAll(
      {required this.width,
      required this.height,
      required this.total,
      required this.onSelect,
      required this.onFocus});

  @override
  Widget build(BuildContext context) => LiftCard(
        width: width,
        height: height,
        onSelect: onSelect,
        onFocusChange: (f) {
          if (f) onFocus();
        },
        child: ColoredBox(
          color: Ui.raised,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            const Icon(Icons.grid_view_rounded, size: 30, color: Ui.accentBright),
            const SizedBox(height: 10),
            const Text('See all', style: Ui.label),
            Text('$total', style: Ui.caption),
          ]),
        ),
      );
}

class _Skeleton extends StatelessWidget {
  final double width, height;
  const _Skeleton({required this.width, required this.height});

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(color: Ui.surface, borderRadius: BorderRadius.circular(Ui.rMd)),
      );
}

/// A soft chip: "SERIES", "S1 E3", "NEW".
class Tag extends StatelessWidget {
  final String text;
  final Color color;
  const Tag(this.text, {super.key, this.color = Ui.accentBright});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(text,
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 0.8, color: color)),
      );
}

/// Waits a moment before reporting what has focus, so flicking along a row
/// doesn't load details for every poster on the way.
class Debouncer {
  final Duration delay;
  Timer? _t;
  Debouncer(this.delay);
  void run(VoidCallback f) {
    _t?.cancel();
    _t = Timer(delay, f);
  }

  void cancel() => _t?.cancel();
}

/// Fades artwork out towards the left and bottom, so it melts into the page.
class Feathered extends StatelessWidget {
  final Widget child;
  final double left;
  final double bottom;
  const Feathered({super.key, required this.child, this.left = 0.45, this.bottom = 0.35});

  @override
  Widget build(BuildContext context) => ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [Colors.white, Colors.white, Colors.transparent],
          stops: [0, 1 - bottom, 1],
        ).createShader(r),
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: const [Colors.transparent, Colors.transparent, Colors.white],
            stops: [0, 0.03, left],
          ).createShader(r),
          child: child,
        ),
      );
}

/// Scrolls the page's list of rows so the row at [rowContext] sits in the
/// same place every time — at the top of the list, just under the preview —
/// whether the remote came to it from above or below. Pass the row's own
/// context (not a card's), so the row itself doesn't slide sideways.
void settleRow(BuildContext rowContext, {double alignment = 0}) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!rowContext.mounted) return;
    Scrollable.ensureVisible(rowContext,
        alignment: alignment, duration: const Duration(milliseconds: 260), curve: Ui.ease);
  });
}
