import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models.dart';
import 'tv_widgets.dart';

/// Dialog listing channel groups. OK picks a group; holding OK pins/unpins it
/// to the top of the list. Returns the picked group id, or null.
Future<String?> showGroupPicker(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (context) {
      final app = AppScope.of(context);
      final cats = app.categories;
      final screen = MediaQuery.sizeOf(context);
      return Dialog(
        backgroundColor: surface,
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: screen.width < 492 ? screen.width - 32 : 460,
          height: screen.height < 640 ? screen.height - 80 : 560,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 18, 20, 2),
              child: Text('Channel group',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Pin a group to keep it at the top', style: TextStyle(color: muted)),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.all(8),
                itemCount: cats.length,
                itemBuilder: (context, i) => GroupTile(
                  category: cats[i],
                  autofocus: cats[i].id == app.selectedCategory,
                  onSelect: () => Navigator.of(context).pop(cats[i].id),
                ),
              ),
            ),
          ]),
        ),
      );
    },
  );
}

/// One group row: name, pin star, channel count. Hold OK to pin.
class GroupTile extends StatelessWidget {
  final Category category;
  final bool autofocus;
  final VoidCallback onSelect;
  final ValueChanged<bool>? onFocusChange;
  final bool focusOnTap;

  const GroupTile({
    super.key,
    required this.category,
    required this.onSelect,
    this.autofocus = false,
    this.onFocusChange,
    this.focusOnTap = false,
  });

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final c = category;
    final selected = c.id == app.selectedCategory;
    final pinned = app.isPinned(c.id);
    final special = AppState.isBuiltIn(c.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: FocusTile(
        autofocus: autofocus,
        selected: selected,
        focusOnTap: focusOnTap,
        onFocusChange: onFocusChange,
        onSelect: onSelect,
        onLongSelect: special ? null : () => app.togglePinnedCategory(c.id),
        child: Row(children: [
          if (c.id == AppState.favId) ...[
            const Icon(Icons.star, size: 18, color: Colors.amber),
            const SizedBox(width: 8),
          ] else if (c.id == AppState.recentId) ...[
            const Icon(Icons.history_rounded, size: 18, color: muted),
            const SizedBox(width: 8),
          ] else if (pinned) ...[
            const Icon(Icons.push_pin, size: 18, color: accent),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(c.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 16, fontWeight: selected ? FontWeight.w700 : FontWeight.w400)),
          ),
          Text('${app.channelsFor(c.id).length}',
              style: const TextStyle(color: muted, fontSize: 13)),
          if (pointerUi && !special)
            PointerIconButton(pinned ? Icons.push_pin : Icons.push_pin_outlined,
                tooltip: pinned ? 'Unpin group' : 'Pin to top',
                color: pinned ? accent : muted,
                size: 18,
                onPressed: () => app.togglePinnedCategory(c.id)),
        ]),
      ),
    );
  }
}
