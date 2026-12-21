import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../server_api.dart';

const accent = Color(0xFF2EC4B6);
const surface = Color(0xFF161B22);
const background = Color(0xFF0D1117);
const muted = Color(0xFF8B949E);

bool isOkKey(LogicalKeyboardKey k) =>
    k == LogicalKeyboardKey.select ||
    k == LogicalKeyboardKey.enter ||
    k == LogicalKeyboardKey.numpadEnter ||
    k == LogicalKeyboardKey.gameButtonA;

/// A D-pad focusable tile. OK (select/enter) fires [onSelect] on key-up;
/// holding OK fires [onLongSelect] instead. Touch and mouse also work.
class FocusTile extends StatefulWidget {
  final Widget child;
  final VoidCallback? onSelect;
  final VoidCallback? onLongSelect;
  final ValueChanged<bool>? onFocusChange;
  final bool autofocus;
  final bool selected;
  final EdgeInsetsGeometry padding;
  final FocusNode? focusNode;

  /// Move the focus here when clicked (lists the remote also moves through).
  final bool focusOnTap;

  const FocusTile({
    super.key,
    required this.child,
    this.onSelect,
    this.onLongSelect,
    this.onFocusChange,
    this.autofocus = false,
    this.selected = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    this.focusNode,
    this.focusOnTap = false,
  });

  @override
  State<FocusTile> createState() => _FocusTileState();
}

class _FocusTileState extends State<FocusTile> {
  bool _focused = false;
  bool _hovered = false;
  DateTime? _downAt;
  bool _longFired = false;
  FocusNode? _ownNode;

  FocusNode get _node => widget.focusNode ?? (_ownNode ??= FocusNode());

  @override
  void dispose() {
    _ownNode?.dispose();
    super.dispose();
  }

  /// A click or tap acts first, then moves the focus here, so the outline
  /// follows the mouse instead of staying on (and later re-acting on) the
  /// item the keyboard or remote was last on.
  void _onTap() {
    widget.onSelect?.call();
    if (widget.focusOnTap && mounted && !_node.hasFocus) _node.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (!isOkKey(e.logicalKey)) return KeyEventResult.ignored;
    if (e is KeyDownEvent) {
      _downAt = DateTime.now();
      _longFired = false;
    } else if (e is KeyRepeatEvent) {
      final down = _downAt;
      if (!_longFired &&
          widget.onLongSelect != null &&
          down != null &&
          DateTime.now().difference(down) > const Duration(milliseconds: 600)) {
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
    return Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      onFocusChange: (f) {
        setState(() => _focused = f);
        widget.onFocusChange?.call(f);
      },
      child: MouseRegion(
        cursor: widget.onSelect == null ? MouseCursor.defer : SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onSelect == null ? null : _onTap,
          onLongPress: widget.onLongSelect,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: widget.padding,
            decoration: BoxDecoration(
              color: _focused
                  ? const Color(0x552EC4B6)
                  : _hovered
                      ? const Color(0x262EC4B6)
                      : widget.selected
                          ? const Color(0x18FFFFFF)
                          : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: _focused ? accent : Colors.transparent,
                width: 2,
              ),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class TvButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool autofocus;
  final bool primary;

  const TvButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.autofocus = false,
    this.primary = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: primary ? const Color(0x332EC4B6) : const Color(0x14FFFFFF),
        borderRadius: BorderRadius.circular(10),
      ),
      child: FocusTile(
        autofocus: autofocus,
        onSelect: onPressed,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 20), const SizedBox(width: 8)],
          Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }
}

class ChannelLogo extends StatelessWidget {
  final String? url;
  final double size;
  const ChannelLogo(this.url, {super.key, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final fallback = Icon(Icons.live_tv, size: size * 0.6, color: muted);
    final u = url;
    return SizedBox(
      width: size,
      height: size,
      child: u == null
          ? fallback
          : Image.network(
              u,
              headers: kIsWeb ? null : ServerApi.headers,
              fit: BoxFit.contain,
              cacheWidth: (size * 2).round(),
              errorBuilder: (_, __, ___) => fallback,
            ),
    );
  }
}

/// A text field that behaves well with a TV remote: moving onto it with the
/// D-pad only selects it; OK (or a tap) opens the on-screen keyboard. Up/Down
/// always move to the next control instead of moving the caret.
class TvTextField extends StatefulWidget {
  final TextEditingController controller;
  final String? label;
  final String? hint;
  final bool autofocus;
  final bool obscure;
  final bool startEditing;
  final TextInputType? keyboardType;
  final TextInputAction textInputAction;
  final ValueChanged<String>? onSubmitted;
  final TextStyle? style;
  final Widget? prefixIcon;
  final FocusNode? focusNode;

  const TvTextField({
    super.key,
    required this.controller,
    this.label,
    this.hint,
    this.autofocus = false,
    this.obscure = false,
    this.startEditing = false,
    this.keyboardType,
    this.textInputAction = TextInputAction.next,
    this.onSubmitted,
    this.style,
    this.prefixIcon,
    this.focusNode,
  });

  @override
  State<TvTextField> createState() => _TvTextFieldState();
}

class _TvTextFieldState extends State<TvTextField> {
  late bool _editing = widget.startEditing;
  late final FocusNode _node = widget.focusNode ?? FocusNode();

  @override
  void initState() {
    super.initState();
    _node.addListener(() {
      if (!_node.hasFocus && _editing) setState(() => _editing = false);
    });
  }

  @override
  void dispose() {
    if (widget.focusNode == null) _node.dispose();
    super.dispose();
  }

  void _startEditing() {
    if (_editing) return;
    setState(() => _editing = true);
    _node.requestFocus();
  }

  /// Mouse-and-keyboard devices (website, desktop) can always type; on a TV
  /// the field is read-only until OK, so no keyboard pops up while browsing.
  bool get _typing => _editing || pointerUi;

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (!_typing && isOkKey(e.logicalKey)) {
      if (e is KeyUpEvent) _startEditing();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.arrowUp):
            DirectionalFocusIntent(TraversalDirection.up, ignoreTextFields: false),
        SingleActivator(LogicalKeyboardKey.arrowDown):
            DirectionalFocusIntent(TraversalDirection.down, ignoreTextFields: false),
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: TextField(
          controller: widget.controller,
          focusNode: _node,
          autofocus: widget.autofocus,
          // Read-only until OK is pressed: no keyboard pops up while browsing.
          readOnly: !_typing,
          showCursor: _typing,
          onTap: _startEditing,
          obscureText: widget.obscure,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: widget.keyboardType,
          textInputAction: widget.textInputAction,
          onSubmitted: widget.onSubmitted,
          style: widget.style,
          decoration: InputDecoration(
            labelText: widget.label,
            hintText: widget.hint ?? (_typing ? null : 'Press OK to type'),
            prefixIcon: widget.prefixIcon,
            filled: true,
            fillColor: surface,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: accent, width: 2),
            ),
          ),
        ),
      ),
    );
  }
}

/// Mouse/touch devices (browser, Linux desktop) get clickable controls
/// (buttons, stars, pins); the Android TV build keeps the remote-only UI.
bool get pointerUi => debugPointerUi ?? (kIsWeb || !Platform.isAndroid);

/// Tests set this to try the TV (remote) behaviour on any machine.
bool? debugPointerUi;

/// Phone-width layout.
bool isCompact(BuildContext context) => MediaQuery.sizeOf(context).width < 700;

/// Screen padding: generous on TVs (overscan), tight on phones.
EdgeInsets screenPadding(BuildContext context) {
  if (isCompact(context)) return const EdgeInsets.fromLTRB(8, 8, 8, 0);
  if (pointerUi) return const EdgeInsets.symmetric(horizontal: 20, vertical: 16);
  return const EdgeInsets.symmetric(horizontal: 28, vertical: 16);
}

/// A small icon button that never takes D-pad focus (for mouse and touch).
class PointerIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final double size;

  const PointerIconButton(this.icon,
      {super.key, required this.tooltip, this.onPressed, this.color, this.size = 22});

  @override
  Widget build(BuildContext context) => ExcludeFocus(
        child: IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          iconSize: size,
          visualDensity: VisualDensity.compact,
          icon: Icon(icon, color: color),
        ),
      );
}

/// A tappable area that tracks its own hover state, so moving the mouse
/// redraws only this widget instead of the whole screen.
class HoverBuilder extends StatefulWidget {
  final Widget Function(bool hovered) builder;
  final VoidCallback? onTap;

  const HoverBuilder({super.key, required this.builder, this.onTap});

  @override
  State<HoverBuilder> createState() => _HoverBuilderState();
}

class _HoverBuilderState extends State<HoverBuilder> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: widget.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: widget.builder(_hovered),
        ),
      );
}

/// The Lumen TV logo (same artwork as the homepage card and the site icons).
class AppLogo extends StatelessWidget {
  final double size;
  const AppLogo({super.key, this.size = 32});

  @override
  Widget build(BuildContext context) => Image.asset(
        'assets/images/logo.png',
        width: size,
        height: size,
        filterQuality: FilterQuality.medium,
        semanticLabel: 'Lumen TV',
      );
}
