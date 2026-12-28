import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:lumen_core/now/answers.dart';
import 'package:lumen_core/now/games.dart';
import 'package:lumen_core/now/on_now.dart' as core;
import 'package:lumen_core/now/pictures.dart';
import 'package:lumen_core/now/scores.dart';
import 'package:lumen_core/now/teams.dart';
import 'package:lumen_core/now/tmdb.dart';
import 'package:lumen_core/vod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_state.dart';
import 'models.dart';
import 'vod/vod_data.dart';

/// Does the server's part when the app is signed in straight to a provider:
/// pictures for what's on, games being played, and what's popular. The same
/// code as the server's, so the answers are the same. Never used with a server.
class LocalNow {
  final AppState app;
  final SharedPreferences prefs;
  LocalNow(this.app, this.prefs);

  static const _keyKey = 'directTmdbKey';
  static const _listsKey = 'directTmdbLists';
  static const _picturesKey = 'directPictures';

  final Teams _teams = Teams();

  /// Replaceable for tests.
  Scores scores = Scores();
  late final LiveGames games = LiveGames(_teams, scores: scores);
  final core.OnNow _picker = core.OnNow();

  /// The viewer's own TMDB key ('' = none), kept on this device.
  String get tmdbKey => prefs.getString(_keyKey) ?? '';

  /// Replaceable for tests.
  Tmdb Function(String key) makeTmdb = Tmdb.new;
  Tmdb? _tmdb;
  Pictures? _pictures;

  Tmdb? get tmdb {
    if (tmdbKey.isEmpty) return null;
    if (_tmdb != null) return _tmdb;
    final t = makeTmdb(tmdbKey);
    try {
      t.restore(jsonDecode(prefs.getString(_listsKey)!) as Map<String, dynamic>);
    } catch (_) {} // none kept yet
    return _tmdb = t;
  }

  /// Sets or ('') removes the key, once TMDB has accepted it. Returns an error
  /// or null.
  Future<String?> setTmdbKey(String key) async {
    key = key.trim();
    if (key.isNotEmpty) {
      if (!RegExp(r'^(?:[0-9a-fA-F]{32}|eyJ[A-Za-z0-9._-]+)$').hasMatch(key)) {
        return "That doesn't look like a TMDB key: the API key is 32 letters and digits.";
      }
      final err = await makeTmdb(key).check();
      if (err != null) return err;
    }
    key.isEmpty ? await prefs.remove(_keyKey) : await prefs.setString(_keyKey, key);
    _tmdb = null;
    _pictures = null;
    app.pictures.clear();
    final lib = _library;
    if (lib != null) await rank(lib);
    app.settingsChanged();
    return null;
  }

  DirectVodRepo? get _repo {
    final v = app.vod;
    return v is DirectVodRepo ? v : null;
  }

  VodLibrary? get _library => _repo?.loaded;

  /// Sorts the on-demand titles by how popular they are.
  Future<void> rank(VodLibrary lib) async {
    _ranking++;
    try {
      await _rank(lib);
    } finally {
      _ranking--;
    }
    _onNow = null;
    app.vodWatched.value++; // Home shows its lists again
  }

  int _ranking = 0;

  Future<void> _rank(VodLibrary lib) async {
    final t = tmdb;
    if (t == null) {
      for (final k in VodKind.values) {
        lib.setScores(k, const {});
      }
    } else {
      if (t.stale && await t.refresh()) {
        await prefs.setString(_listsKey, jsonEncode(t.save()));
      }
      for (final k in VodKind.values) {
        lib.setScores(k, await _match(lib.items(k), t.titles(k)));
      }
    }
  }

  // In the background: tens of thousands of titles.
  static Future<Map<String, double>> _match(List<VodItem> items, List<TmdbTitle> titles) =>
      Isolate.run(() => matchScores(items, titles));

  Future<Map<String, dynamic>?> pictures(Map<String, dynamic> body) {
    final repo = _repo?..load();
    final p = _pictures ??= Pictures(
      tmdb: tmdb,
      teams: _teams,
      read: () async => prefs.getString(_picturesKey),
      write: (s) => prefs.setString(_picturesKey, s),
      keep: 3000,
    );
    return answerPictures(
      body,
      pictures: p,
      programmes: (id) {
        final c = app.channelById(id);
        return c == null ? const [] : app.programmesFor(c);
      },
      library: repo?.loaded,
      libraryLoading: repo?.loading ?? false,
      url: (u) => u,
    );
  }

  Future<Map<String, dynamic>> scoresNow() => answerScores(games);

  (DateTime, core.OnNowRows)? _onNow;

  Future<Map<String, dynamic>?> onNow() async {
    final repo = _repo?..load();
    final now = DateTime.now();
    final busy = app.guideLoading || (repo?.loading ?? false) || _ranking > 0;
    var had = _onNow;
    if (had == null || busy || now.difference(had.$1).inSeconds >= 60) {
      final on = <(Channel, Programme)>[
        for (final c in app.library?.channels ?? const <Channel>[])
          if (c.epgId != null)
            if (app.nowOn(c, now) case final p?) (c, p),
      ];
      await games.check(on, now);
      had = _onNow = (now, _picker.pick(on, games, repo?.loaded, now));
    }
    return answerOnNow(had.$2, more: busy);
  }
}
