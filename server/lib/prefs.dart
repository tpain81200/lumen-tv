import 'dart:convert';
import 'dart:io';

/// Favourite channels, pinned groups, the guide's categories, followed shows
/// and reminders, shared by every device that signs in.
/// Stored as JSON in the data folder; written atomically (temp file + rename).
/// Changes are applied as add/remove operations so two devices editing at the
/// same time don't overwrite each other. Lists keep their order: new items go
/// at the end, and [reorder] moves them.
class PrefsStore {
  static const maxItems = 5000;
  static final _idRe = RegExp(r'^[A-Za-z0-9_.:\-]{1,200}$');
  static const kinds = {'favorites', 'pinnedGroups', 'guideGroups', 'shows', 'reminders'};

  final File file;
  final Map<String, Set<String>> _sets = {for (final k in kinds) k: <String>{}};
  int updatedAt = 0;
  Future<void> _writing = Future.value();

  PrefsStore(String dataDir, {String fileName = 'prefs.json'}) : file = File('$dataDir/$fileName');

  Future<void> load() async {
    try {
      if (!await file.exists()) return;
      final j = jsonDecode(await file.readAsString());
      if (j is! Map) return;
      for (final k in kinds) {
        final list = j[k];
        if (list is List) _sets[k] = {for (final v in list) if (v is String && _idRe.hasMatch(v)) v};
      }
      updatedAt = (j['updatedAt'] as num?)?.toInt() ?? 0;
    } catch (_) {
      // A damaged file starts empty rather than stopping the server.
    }
  }

  Map<String, dynamic> toJson() => {
        for (final k in kinds) k: _sets[k]!.toList(),
        // Tells apps the lists are in the user's order (older servers sorted them).
        'ordered': true,
        'updatedAt': updatedAt,
      };

  /// Puts [ids] first, in that order; anything not listed keeps its place
  /// after them, and ids not in the list are ignored. Returns an error, or null.
  Future<String?> reorder(String kind, List<String> ids) async {
    if (!kinds.contains(kind)) return 'unknown list';
    if (ids.length > maxItems || ids.any((id) => !_idRe.hasMatch(id))) return 'bad id';
    final set = _sets[kind]!;
    final next = <String>{for (final id in ids) if (set.contains(id)) id, ...set};
    _sets[kind] = next;
    updatedAt = DateTime.now().millisecondsSinceEpoch;
    await _save();
    return null;
  }

  /// Makes [kind] exactly [ids], in that order. Returns an error, or null.
  Future<String?> replace(String kind, List<String> ids) async {
    if (!kinds.contains(kind)) return 'unknown list';
    if (ids.length > maxItems || ids.any((id) => !_idRe.hasMatch(id))) return 'bad id';
    _sets[kind] = {...ids};
    updatedAt = DateTime.now().millisecondsSinceEpoch;
    await _save();
    return null;
  }

  /// Adds or removes [ids] in [kind]. Returns an error message, or null.
  Future<String?> apply(String kind, Iterable<String> ids, bool on) async {
    if (!kinds.contains(kind)) return 'unknown list';
    final set = _sets[kind]!;
    for (final id in ids) {
      if (!_idRe.hasMatch(id)) return 'bad id';
      if (on) {
        if (set.length >= maxItems) return 'too many items';
        set.add(id);
      } else {
        set.remove(id);
      }
    }
    updatedAt = DateTime.now().millisecondsSinceEpoch;
    await _save();
    return null;
  }

  Future<void> _save() {
    final data = jsonEncode(toJson());
    _writing = _writing.then((_) async {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(data, flush: true);
      await tmp.rename(file.path);
    });
    return _writing;
  }
}
