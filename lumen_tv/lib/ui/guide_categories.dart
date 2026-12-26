import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../my_tv.dart';
import 'tv_widgets.dart';

/// A category's name as shown above the guide.
String guideCategoryName(AppState app, String id) => switch (id) {
      AppState.allId => 'All',
      AppState.favId => 'Favourites',
      AppState.recentId => 'Recent',
      _ => Topic.values.where((t) => t.id == id).firstOrNull?.name_ ?? app.categoryName(id),
    };

/// Choose which categories are above the guide, and their order.
Future<void> showGuideCategories(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const GuideCategoriesDialog());

/// Remote: OK shows or hides a category; hold OK to pick it up, Up/Down to
/// move it, OK to put it down. Mouse and touch: click to show or hide, arrows
/// to move.
class GuideCategoriesDialog extends StatefulWidget {
  const GuideCategoriesDialog({super.key});

  @override
  State<GuideCategoriesDialog> createState() => _GuideCategoriesDialogState();
}

class _GuideCategoriesDialogState extends State<GuideCategoriesDialog> {
  static const _rowH = 50.0;

  /// Rows that aren't categories.
  static const _hiddenHeading = ':hidden', _reset = ':reset';

  final _focus = FocusNode(debugLabel: 'guide-categories');
  final _scroll = ScrollController();
  int _at = 0;
  bool _moving = false;

  /// Keys are being used: show where the selection is.
  bool _keys = !pointerUi;
  Timer? _hold;
  bool _okDown = false;

  @override
  void dispose() {
    _hold?.cancel();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool _exists(AppState app, String id) =>
      id == AppState.allId ||
      id == AppState.favId ||
      id == AppState.recentId ||
      app.channelsFor(id).isNotEmpty;

  /// Shown ones in order, then the rest.
  List<String> _rows(AppState app) {
    final on = [
      for (final id in app.guideCategories)
        if (_exists(app, id)) id
    ];
    final off = [
      for (final c in {AppState.favId, AppState.recentId, for (final c in app.categories) c.id})
        if (!on.contains(c) && _exists(app, c)) c
    ];
    return [
      ...on,
      if (app.guideGroups.isNotEmpty) _reset,
      if (off.isNotEmpty) _hiddenHeading,
      ...off,
    ];
  }

  void _go(int i) {
    setState(() => _at = i);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final p = _scroll.position, top = _at * _rowH;
      if (top < p.pixels) {
        _scroll.jumpTo(math.max(0, top - _rowH));
      } else if (top + _rowH > p.pixels + p.viewportDimension) {
        _scroll.jumpTo(math.min(p.maxScrollExtent, top + 2 * _rowH - p.viewportDimension));
      }
    });
  }

  void _step(AppState app, int d) {
    final rows = _rows(app);
    if (_moving) {
      _move(app, _at, d);
      return;
    }
    var i = _at + d;
    if (i >= 0 && i < rows.length && rows[i] == _hiddenHeading) i += d;
    if (i >= 0 && i < rows.length) _go(i);
  }

  void _move(AppState app, int i, int d) {
    final rows = _rows(app);
    final to = i + d;
    if (to < 0 || to >= rows.length || !app.guideCategories.contains(rows[to])) return;
    app.moveOnGuide(rows[i], rows[to]);
    _go(to);
  }

  void _toggle(AppState app, String id) {
    if (id == _reset) {
      app.resetGuide();
      _go(0);
      return;
    }
    if (id == AppState.allId) return;
    final on = !app.guideCategories.contains(id);
    final was = _rows(app).length;
    app.showOnGuide(id, on);
    // Stay where you were in the list, so several can be picked in a row.
    final rows = _rows(app);
    var i = on ? _at + 1 + (rows.length - was) : _at;
    i = i.clamp(0, rows.length - 1);
    if (rows[i] == _hiddenHeading) i--;
    _go(i);
  }

  KeyEventResult _onKey(AppState app, KeyEvent e) {
    final k = e.logicalKey;
    final press = e is! KeyUpEvent;
    if (press && !_keys) setState(() => _keys = true);
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      if (press) _step(app, k == LogicalKeyboardKey.arrowUp ? -1 : 1);
      return KeyEventResult.handled;
    }
    if (!isOkKey(k)) return KeyEventResult.ignored;
    if (e is KeyDownEvent) {
      _okDown = true;
      _hold?.cancel();
      _hold = Timer(const Duration(milliseconds: 550), () {
        if (!mounted || !_okDown || _moving) return;
        if (!app.guideCategories.contains(_rows(app)[_at])) return;
        _okDown = false;
        setState(() => _moving = true);
      });
    } else if (e is KeyUpEvent) {
      _hold?.cancel();
      if (_okDown) _moving ? setState(() => _moving = false) : _toggle(app, _rows(app)[_at]);
      _okDown = false;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final rows = _rows(app);
    if (_at >= rows.length) _at = rows.length - 1;
    final screen = MediaQuery.sizeOf(context);
    return PopScope(
      canPop: !_moving,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) setState(() => _moving = false);
      },
      child: Dialog(
        backgroundColor: Ui.panel,
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Ui.rXl), side: const BorderSide(color: Ui.line)),
        child: SizedBox(
          width: math.min(520, screen.width - 32),
          height: math.min(620, screen.height - 48),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 16, 10, 0),
              child: Row(children: [
                const Expanded(child: Text('Guide categories', style: Ui.title)),
                if (pointerUi)
                  PointerIconButton(Icons.close_rounded,
                      tooltip: 'Close', onPressed: () => Navigator.of(context).pop()),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 4, 22, 10),
              child: Text(
                  _moving
                      ? 'Up and Down to move it, OK to put it down'
                      : pointerUi
                          ? 'Tap to show or hide, arrows to move'
                          : 'OK: show or hide  ·  hold OK: move',
                  style: Ui.caption.copyWith(fontSize: 14, color: _moving ? accent : Ui.dim)),
            ),
            Expanded(
              child: Focus(
                focusNode: _focus,
                autofocus: true,
                onKeyEvent: (_, e) => _onKey(app, e),
                child: ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  itemExtent: _rowH,
                  itemCount: rows.length,
                  itemBuilder: (context, i) => _row(app, rows, i),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _row(AppState app, List<String> rows, int i) {
    final id = rows[i];
    if (id == _hiddenHeading) {
      return const Padding(
        padding: EdgeInsets.only(left: 12, bottom: 6),
        child: Align(
            alignment: Alignment.bottomLeft, child: Text('Not on the guide', style: Ui.caption)),
      );
    }
    final reset = id == _reset;
    final on = !reset && app.guideCategories.contains(id);
    final here = i == _at && _keys;
    final moving = here && _moving;
    final fg = here ? (moving ? Ui.onAccent : Ui.bg) : (on || reset ? Ui.text : Ui.dim);
    void tap() {
      _at = i;
      _toggle(app, id);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: HoverBuilder(
        onTap: tap,
        builder: (hover) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: moving
                ? Ui.accentBright
                : here
                    ? Ui.text
                    : hover
                        ? const Color(0xFF242B3A)
                        : (on ? Ui.raised : Colors.transparent),
            borderRadius: BorderRadius.circular(Ui.rSm + 2),
          ),
          child: Row(children: [
            Icon(
                reset
                    ? Icons.restart_alt_rounded
                    : moving
                        ? Icons.unfold_more_rounded
                        : on
                            ? Icons.check_circle_rounded
                            : Icons.circle_outlined,
                size: 20,
                color: here ? fg : (on ? accent : Ui.faint)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(reset ? 'Back to the usual categories' : guideCategoryName(app, id),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: fg)),
            ),
            if (id == AppState.allId)
              Text('always shown', style: Ui.caption.copyWith(color: here ? fg : null)),
            if (pointerUi && on) ...[
              PointerIconButton(Icons.keyboard_arrow_up_rounded,
                  tooltip: 'Move up', size: 22, onPressed: () => _move(app, i, -1)),
              PointerIconButton(Icons.keyboard_arrow_down_rounded,
                  tooltip: 'Move down', size: 22, onPressed: () => _move(app, i, 1)),
            ],
          ]),
        ),
      ),
    );
  }
}
